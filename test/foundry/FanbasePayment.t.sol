// SPDX-License-Identifier: MIT
// Rules P1-P9 of the tariff payment and the bugs of the first FanbasePayment (audits 2026-12-11, 2026-12-14).
pragma solidity 0.8.18;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "../../contracts/FanbasePayment.sol";

contract Dollar is ERC20 {
    uint8 private immutable _dec;

    constructor(uint8 dec) ERC20("Dollar", "USD") {
        _dec = dec;
    }

    function decimals() public view override returns (uint8) {
        return _dec;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev like USDT on Ethereum: transferFrom and approve return nothing
contract NoReturnDollar {
    uint8 public constant decimals = 6;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transferFrom(address from, address to, uint256 amount) external {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}

/// @dev returns false instead of reverting
contract FalseDollar {
    uint8 public constant decimals = 6;

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }
}

contract FanbasePaymentTest is Test {
    event Subscribed(address indexed user, uint8 indexed plan, address indexed token, uint256 amount, uint256 expiry);
    event DomainChanged(address indexed user, string domain);
    event PlanValueChanged(uint8 indexed plan, uint256 value);
    event PayableTokenAdded(address indexed token, uint8 decimals);
    event PayableTokenRemoved(address indexed token);
    event CollectorChanged(address indexed collector);

    uint8 constant FREE = 0;
    uint8 constant ADV_M = 2;
    uint8 constant ENT_M = 3;
    uint8 constant ADV_Y = 5;
    uint8 constant ENT_Y = 6;

    address admin = makeAddr("admin");
    address collector = makeAddr("collector");
    address bob = makeAddr("bob");
    address alice;
    uint256 aliceKey;

    Dollar usd; // 6 decimals
    Dollar usd18; // as on BNB Chain
    FanbasePayment pay;

    function setUp() public {
        vm.warp(1_800_000_000);
        (alice, aliceKey) = makeAddrAndKey("alice");
        usd = new Dollar(6);
        usd18 = new Dollar(18);
        pay = new FanbasePayment(admin, collector, _tokens(address(usd), address(usd18)));
        _fund(alice);
        _fund(bob);
    }

    function _tokens(address a, address b) internal pure returns (address[] memory list) {
        list = new address[](2);
        list[0] = a;
        list[1] = b;
    }

    function _fund(address user) internal {
        usd.mint(user, 1e6 * 1e6);
        usd18.mint(user, 1e6 * 1e18);
        vm.startPrank(user);
        usd.approve(address(pay), type(uint256).max);
        usd18.approve(address(pay), type(uint256).max);
        vm.stopPrank();
    }

    function _subscribe(address user, uint8 plan) internal returns (bytes32) {
        vm.prank(user);
        return pay.subscribe(plan, address(usd));
    }

    function _paidPlan(uint256 seed) internal pure returns (uint8) {
        return [ADV_M, ENT_M, ADV_Y, ENT_Y][seed % 4];
    }

    // ---- prices and terms ----

    function test_pricesAndTermsAreThoseOfTheSite() public {
        uint8[5] memory plans = [FREE, ADV_M, ENT_M, ADV_Y, ENT_Y];
        uint16[5] memory prices = [0, 39, 59, 299, 499];
        uint16[5] memory termDays = [365, 30, 30, 365, 365];
        for (uint256 i = 0; i < 5; i++) {
            assertEq(pay.planToValue(plans[i]), prices[i]);
            assertEq(pay.planToDeadline(plans[i]), uint256(termDays[i]) * 1 days);

            address user = address(uint160(0x1000 + i));
            _fund(user);
            uint256 before = usd.balanceOf(collector);
            _subscribe(user, plans[i]);
            assertEq(usd.balanceOf(collector) - before, uint256(prices[i]) * 1e6);
            assertEq(pay.userToExpiry(user), block.timestamp + uint256(termDays[i]) * 1 days);
            assertEq(pay.userToPlan(user), plans[i]);
            assertEq(pay.userToPayableToken(user), address(usd));
        }
    }

    function test_subscribe_event() public {
        vm.expectEmit(true, true, true, true);
        emit Subscribed(alice, ENT_Y, address(usd), 499e6, block.timestamp + 365 days);
        _subscribe(alice, ENT_Y);
    }

    function test_tokenWith18Decimals() public {
        vm.prank(alice);
        pay.subscribe(ADV_M, address(usd18));
        assertEq(usd18.balanceOf(collector), 39e18);
    }

    function testFuzz_unknownPlansAreRefused(uint8 plan) public {
        vm.assume(plan != FREE && plan != ADV_M && plan != ENT_M && plan != ADV_Y && plan != ENT_Y);
        vm.prank(alice);
        vm.expectRevert("unknown plan");
        pay.subscribe(plan, address(usd));

        _subscribe(alice, FREE);
        vm.prank(alice);
        vm.expectRevert("unknown plan");
        pay.changePlan(plan);
    }

    // ---- P1: no paid plan without the full price in an accepted token ----

    function test_P1_foreignTokenIsRefused() public {
        Dollar fake = new Dollar(6);
        fake.mint(alice, 1e12);
        vm.startPrank(alice);
        fake.approve(address(pay), type(uint256).max);
        vm.expectRevert("unregistered token");
        pay.subscribe(ENT_Y, address(fake));
        vm.expectRevert("unregistered token");
        pay.subscribe(FREE, address(fake));
        vm.expectRevert("unregistered token");
        pay.subscribe(ENT_Y, address(0));
        vm.stopPrank();
    }

    function test_P1_removedTokenIsRefusedEverywhere() public {
        _subscribe(alice, ADV_M);
        vm.prank(admin);
        pay.removePayableToken(address(usd));

        vm.startPrank(alice);
        vm.expectRevert("unregistered token");
        pay.pay();
        vm.expectRevert("unregistered token");
        pay.changePlan(ENT_M);
        vm.expectRevert("unregistered token");
        pay.subscribe(ADV_M, address(usd));
        // another accepted token works and the days are kept
        pay.subscribe(ADV_M, address(usd18));
        vm.stopPrank();
        assertEq(pay.userToExpiry(alice), block.timestamp + 60 days);
        assertEq(pay.userToPayableToken(alice), address(usd18));
    }

    function test_P1_oneUnitShortOfThePrice() public {
        vm.startPrank(alice);
        usd.approve(address(pay), 39e6 - 1);
        vm.expectRevert("ERC20: insufficient allowance");
        pay.subscribe(ADV_M, address(usd));
        usd.approve(address(pay), type(uint256).max);
        usd.transfer(bob, usd.balanceOf(alice) - (39e6 - 1));
        vm.expectRevert("ERC20: transfer amount exceeds balance");
        pay.subscribe(ADV_M, address(usd));
        vm.stopPrank();
        assertEq(pay.userToExpiry(alice), 0);
    }

    function test_P1_tokenReturningFalseIsNotAPayment() public {
        FalseDollar bad = new FalseDollar();
        vm.prank(admin);
        pay.addPayableToken(address(bad));
        vm.prank(alice);
        vm.expectRevert("SafeERC20: ERC20 operation did not succeed");
        pay.subscribe(ENT_Y, address(bad));
    }

    function test_P1_fromFreeToPaidCostsTheFullPrice() public {
        _subscribe(alice, FREE);
        vm.startPrank(alice);
        usd.approve(address(pay), 0);
        vm.expectRevert("ERC20: insufficient allowance");
        pay.changePlan(ENT_Y);
        usd.approve(address(pay), 499e6);
        pay.changePlan(ENT_Y);
        vm.stopPrank();
        assertEq(usd.balanceOf(collector), 499e6);
        // the year of the free plan is not added to the paid one
        assertEq(pay.userToExpiry(alice), block.timestamp + 365 days);
    }

    // ---- P2: no money in the contract, only the caller pays ----

    function test_P2_onlyTheCallerPays() public {
        uint256 bobs = usd.balanceOf(bob);
        uint256 alices = usd.balanceOf(alice);
        _subscribe(alice, ADV_M); // bob has an open approval too
        assertEq(usd.balanceOf(bob), bobs);
        assertEq(usd.balanceOf(alice), alices - 39e6);
        assertEq(usd.balanceOf(collector), 39e6);
        assertEq(usd.balanceOf(address(pay)), 0);
        assertEq(pay.userToExpiry(bob), 0);
    }

    // ---- P3: paid days of the same tier are kept ----

    function test_P3_earlyRenewalAddsTheTerm() public {
        _subscribe(alice, ADV_M);
        uint256 expiry = pay.userToExpiry(alice);
        skip(10 days);
        vm.prank(alice);
        pay.pay();
        assertEq(pay.userToExpiry(alice), expiry + 30 days);
        assertEq(usd.balanceOf(collector), 78e6);
    }

    function test_P3_subscribeToTheSamePlanAlsoAdds() public {
        _subscribe(alice, ENT_Y);
        uint256 expiry = pay.userToExpiry(alice);
        skip(1 days);
        _subscribe(alice, ENT_Y);
        assertEq(pay.userToExpiry(alice), expiry + 365 days);
    }

    function test_P3_renewalAfterTheEndStartsNow() public {
        _subscribe(alice, ADV_M);
        skip(50 days);
        vm.prank(alice);
        pay.pay();
        assertEq(pay.userToExpiry(alice), block.timestamp + 30 days);
    }

    function test_P3_monthAndYearOfOneTierKeepTheDays() public {
        uint8[2] memory month = [ADV_M, ENT_M];
        uint8[2] memory year = [ADV_Y, ENT_Y];
        for (uint256 i = 0; i < 2; i++) {
            address user = i == 0 ? alice : bob;
            _subscribe(user, month[i]);
            vm.prank(user);
            pay.changePlan(year[i]);
            assertEq(pay.userToExpiry(user), block.timestamp + 395 days);
            vm.prank(user);
            pay.changePlan(month[i]);
            assertEq(pay.userToExpiry(user), block.timestamp + 425 days);
        }
    }

    function test_P3_anotherTierStartsNow() public {
        uint8[5] memory plans = [FREE, ADV_M, ENT_M, ADV_Y, ENT_Y];
        uint8[5] memory tiers = [0, 2, 3, 2, 3];
        for (uint256 i = 0; i < 5; i++) {
            for (uint256 j = 0; j < 5; j++) {
                if (tiers[i] == tiers[j]) continue;
                address user = address(uint160(0x2000 + i * 10 + j));
                _fund(user);
                _subscribe(user, plans[i]);
                skip(1 days);
                uint256 before = usd.balanceOf(collector);
                vm.prank(user);
                pay.changePlan(plans[j]);
                assertEq(pay.userToExpiry(user), block.timestamp + pay.planToDeadline(plans[j]));
                assertEq(usd.balanceOf(collector) - before, pay.planToValue(plans[j]) * 1e6);
            }
        }
    }

    function test_changeToTheCurrentPlanIsRefused() public {
        _subscribe(alice, ADV_M);
        vm.prank(alice);
        vm.expectRevert("can't change to current plan");
        pay.changePlan(ADV_M);
    }

    function test_withoutASubscription() public {
        vm.startPrank(alice);
        vm.expectRevert("unsubscribed user");
        pay.pay();
        vm.expectRevert("unsubscribed user");
        pay.changePlan(ADV_M);
        vm.expectRevert("unsubscribed user");
        pay.registerDomain("example.com");
        vm.expectRevert("domain is not registered");
        pay.changeDomain("example.com");
        vm.stopPrank();
        assertEq(pay.getUserLastPayedTimestamp(alice), 0);
        assertEq(pay.userToPayableToken(alice), address(0)); // the site reads this as "no plan"
    }

    // ---- P4: one key, always the current plan and domain ----

    function test_P4_oneKeyForAllPlans() public {
        bytes32 key = _subscribe(alice, ENT_M);
        assertEq(key, keccak256(abi.encode(block.chainid, address(pay), alice)));
        assertEq(pay.getHashTokenToPlan(key), ENT_M);

        vm.prank(alice);
        pay.changePlan(FREE); // the first contract kept Enterprise on the key here
        assertEq(pay.getHashTokenToPlan(key), FREE);

        vm.prank(alice);
        pay.changePlan(ADV_Y); // and did not show a paid upgrade
        assertEq(pay.getHashTokenToPlan(key), ADV_Y);

        assertEq(_subscribe(alice, ENT_Y), key); // and left an old working key here
        assertEq(pay.getHashTokenToPlan(key), ENT_Y);
        assertTrue(key != _subscribe(bob, ENT_Y));
    }

    function test_P4_keyStopsExactlyAtTheEnd() public {
        bytes32 key = _subscribe(alice, ADV_M);
        assertTrue(pay.verifyHashKey(key));
        skip(30 days - 1);
        assertTrue(pay.verifyHashKey(key));
        skip(1);
        assertFalse(pay.verifyHashKey(key));
        vm.prank(alice);
        pay.pay();
        assertTrue(pay.verifyHashKey(key));
    }

    function test_P4_unknownKey() public {
        vm.expectRevert("unregistered hash token");
        pay.verifyHashKey(bytes32(uint256(1)));
        vm.expectRevert("unregistered hash token");
        pay.verifyHashKey(bytes32(0));
    }

    function test_P4_domain() public {
        bytes32 key = _subscribe(alice, ADV_M);
        vm.startPrank(alice);
        vm.expectRevert("domain is not registered");
        pay.changeDomain("example.com");
        vm.expectRevert("empty domain");
        pay.registerDomain("");

        vm.expectEmit(true, true, true, true);
        emit DomainChanged(alice, "example.com");
        pay.registerDomain("example.com");
        vm.expectRevert("domain already registered");
        pay.registerDomain("other.com");
        vm.expectRevert("can't change to same domain");
        pay.changeDomain("example.com");
        vm.expectRevert("empty domain");
        pay.changeDomain("");
        pay.changeDomain("shop.example.com");
        pay.changePlan(ENT_M);
        vm.stopPrank();

        assertEq(pay.gethashTokenToDomain(key), "shop.example.com");
        assertEq(pay.getUserToDomain(alice), "shop.example.com");
        assertEq(pay.getUserToDomain(bob), "");
    }

    function test_P4_keyBySignature() public {
        bytes32 key = _subscribe(alice, ADV_M);
        bytes32 message = keccak256("message of the site");
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(aliceKey, ECDSA.toEthSignedMessageHash(message));
        bytes memory signature = abi.encodePacked(r, s, v);
        assertEq(pay.getUserHashToken(message, signature, alice), key);
        vm.expectRevert("verification failed");
        pay.getUserHashToken(message, signature, bob);
        vm.expectRevert("verification failed");
        pay.getUserHashToken(keccak256("other"), signature, alice);
        vm.expectRevert("ECDSA: invalid signature");
        pay.getUserHashToken(message, abi.encodePacked(r, s, uint8(0)), address(0));
    }

    /// the backend shows the expiry as getUserLastPayedTimestamp + planToDeadline
    function testFuzz_expirySeenByTheBackend(uint256 a, uint256 b, uint32 wait) public {
        _subscribe(alice, _paidPlan(a));
        skip(wait % 500 days);
        _subscribe(alice, _paidPlan(b));
        assertEq(
            pay.getUserLastPayedTimestamp(alice) + pay.planToDeadline(pay.userToPlan(alice)),
            pay.userToExpiry(alice)
        );
    }

    // ---- P5: settings act on new payments only ----

    function test_P5_newPrice() public {
        bytes32 key = _subscribe(alice, ADV_M);
        uint256 expiry = pay.userToExpiry(alice);
        vm.expectEmit(true, true, true, true);
        emit PlanValueChanged(ADV_M, 45);
        vm.prank(admin);
        pay.setPlanValue(ADV_M, 45);
        assertEq(pay.userToExpiry(alice), expiry);
        assertTrue(pay.verifyHashKey(key));
        vm.prank(alice);
        pay.pay();
        assertEq(usd.balanceOf(collector), 39e6 + 45e6);
    }

    function test_P5_removedTokenKeepsThePaidTerm() public {
        bytes32 key = _subscribe(alice, ADV_M);
        vm.expectEmit(true, true, true, true);
        emit PayableTokenRemoved(address(usd));
        vm.prank(admin);
        pay.removePayableToken(address(usd));
        skip(30 days - 1);
        assertTrue(pay.verifyHashKey(key));
        assertEq(pay.getHashTokenToPlan(key), ADV_M);
    }

    // ---- P6: the owner changes settings only ----

    function test_P6_onlyTheOwner() public {
        assertEq(pay.owner(), admin);
        vm.startPrank(alice);
        vm.expectRevert("Ownable: caller is not the owner");
        pay.setPlanValue(ADV_M, 1);
        vm.expectRevert("Ownable: caller is not the owner");
        pay.addPayableToken(address(1));
        vm.expectRevert("Ownable: caller is not the owner");
        pay.removePayableToken(address(usd));
        vm.expectRevert("Ownable: caller is not the owner");
        pay.setCollector(alice);
        vm.stopPrank();
        // the deployer has no rights either
        vm.expectRevert("Ownable: caller is not the owner");
        pay.setCollector(address(this));
    }

    function test_P6_settingsHaveLimits() public {
        vm.startPrank(admin);
        vm.expectRevert("zero price");
        pay.setPlanValue(ADV_M, 0);
        vm.expectRevert("not a paid plan");
        pay.setPlanValue(FREE, 10);
        vm.expectRevert("not a paid plan");
        pay.setPlanValue(1, 19);
        vm.expectRevert("not a paid plan");
        pay.setPlanValue(4, 99);
        vm.expectRevert("wrong collector");
        pay.setCollector(address(0));
        vm.expectRevert("wrong collector");
        pay.setCollector(address(pay)); // the money would be locked in the contract
        vm.stopPrank();
    }

    function test_P6_newCollectorGetsNewPayments() public {
        _subscribe(alice, ADV_M);
        address next = makeAddr("next");
        vm.expectEmit(true, true, true, true);
        emit CollectorChanged(next);
        vm.prank(admin);
        pay.setCollector(next);
        _subscribe(bob, ENT_M);
        assertEq(usd.balanceOf(collector), 39e6);
        assertEq(usd.balanceOf(next), 59e6);
    }

    function test_constructorChecks() public {
        address[] memory list = _tokens(address(usd), address(usd18));
        vm.expectRevert("zero admin");
        new FanbasePayment(address(0), collector, list);
        vm.expectRevert("wrong collector");
        new FanbasePayment(admin, address(0), list);
        vm.expectRevert("token already registered");
        new FanbasePayment(admin, collector, _tokens(address(usd), address(usd)));
    }

    // ---- P9: accepted tokens ----

    function test_P9_usdtOfEthereum() public {
        NoReturnDollar usdt = new NoReturnDollar();
        usdt.mint(alice, 39e6);
        vm.prank(admin);
        pay.addPayableToken(address(usdt));
        vm.startPrank(alice);
        usdt.approve(address(pay), 39e6);
        pay.subscribe(ADV_M, address(usdt));
        vm.stopPrank();
        assertEq(usdt.balanceOf(collector), 39e6);
    }

    function test_P9_tokenList() public {
        Dollar third = new Dollar(8);
        Dollar zero = new Dollar(0);
        vm.startPrank(admin);
        vm.expectEmit(true, true, true, true);
        emit PayableTokenAdded(address(third), 8);
        pay.addPayableToken(address(third));
        assertEq(pay.payableTokenToDecimal(address(third)), 8);

        vm.expectRevert("token already registered");
        pay.addPayableToken(address(usd));
        vm.expectRevert("token without decimals");
        pay.addPayableToken(address(zero));
        vm.expectRevert();
        pay.addPayableToken(makeAddr("not a contract"));
        vm.expectRevert("unregistered token");
        pay.removePayableToken(address(zero));

        // first, then last, then the only one
        pay.removePayableToken(address(usd));
        address[] memory list = pay.getPayableTokens();
        assertEq(list.length, 2);
        assertEq(list[0], address(third));
        assertEq(list[1], address(usd18));
        pay.removePayableToken(address(usd18));
        list = pay.getPayableTokens();
        assertEq(list.length, 1);
        assertEq(list[0], address(third));
        pay.removePayableToken(address(third));
        assertEq(pay.getPayableTokens().length, 0);

        pay.addPayableToken(address(usd));
        assertEq(pay.getPayableTokens()[0], address(usd));
        vm.stopPrank();
    }
}

/// @dev random users, plans, waits and settings; keeps its own account of what must be true
contract PaymentHandler is Test {
    FanbasePayment public pay;
    Dollar[2] public tokens;
    address public admin;

    address[3] public users = [address(0xA1), address(0xA2), address(0xA3)];
    uint8[5] internal plans = [0, 2, 3, 5, 6];
    uint8[7] internal tier = [0, 99, 2, 3, 99, 2, 3];
    uint256[7] internal term = [uint256(365 days), 0, 30 days, 30 days, 0, 365 days, 365 days];

    mapping(address => uint256) public expiry;
    mapping(address => uint8) public plan;
    mapping(address => bytes32) public key;
    uint256[2] public paid;

    constructor(FanbasePayment pay_, Dollar a, Dollar b, address admin_) {
        pay = pay_;
        tokens = [a, b];
        admin = admin_;
        for (uint256 i = 0; i < 3; i++) {
            for (uint256 t = 0; t < 2; t++) {
                tokens[t].mint(users[i], 1e40);
                vm.prank(users[i]);
                tokens[t].approve(address(pay), type(uint256).max);
            }
        }
    }

    function subscribe(uint256 u, uint256 p, uint256 t) external {
        address user = users[u % 3];
        t = t % 2;
        if (pay.payableTokenToDecimal(address(tokens[t])) == 0) return;
        vm.prank(user);
        bytes32 k = pay.subscribe(plans[p % 5], address(tokens[t]));
        if (key[user] == bytes32(0)) key[user] = k;
        _count(user, plans[p % 5], t);
    }

    function renew(uint256 u) external {
        address user = users[u % 3];
        uint256 t = _token(user);
        if (key[user] == bytes32(0) || pay.payableTokenToDecimal(address(tokens[t])) == 0) return;
        vm.prank(user);
        pay.pay();
        _count(user, plan[user], t);
    }

    function changePlan(uint256 u, uint256 p) external {
        address user = users[u % 3];
        uint256 t = _token(user);
        if (key[user] == bytes32(0) || plan[user] == plans[p % 5]) return;
        if (pay.payableTokenToDecimal(address(tokens[t])) == 0) return;
        vm.prank(user);
        pay.changePlan(plans[p % 5]);
        _count(user, plans[p % 5], t);
    }

    function setPrice(uint256 p, uint256 value) external {
        vm.prank(admin);
        pay.setPlanValue(plans[1 + (p % 4)], bound(value, 1, 10_000));
    }

    function toggleToken(uint256 t) external {
        address token = address(tokens[t % 2]);
        bool accepted = pay.payableTokenToDecimal(token) > 0;
        vm.prank(admin);
        if (accepted) pay.removePayableToken(token);
        else pay.addPayableToken(token);
    }

    function wait_(uint256 time) external {
        skip(bound(time, 1, 200 days));
    }

    function _token(address user) internal view returns (uint256) {
        return pay.userToPayableToken(user) == address(tokens[0]) ? 0 : 1;
    }

    function _count(address user, uint8 p, uint256 t) internal {
        uint256 from = expiry[user] > block.timestamp && tier[plan[user]] == tier[p] ? expiry[user] : block.timestamp;
        expiry[user] = from + term[p];
        plan[user] = p;
        paid[t] += pay.planToValue(p) * 10 ** tokens[t].decimals();
    }
}

contract FanbasePaymentInvariants is Test {
    FanbasePayment pay;
    PaymentHandler handler;
    Dollar usd;
    Dollar usd18;
    address collector = makeAddr("collector");

    function setUp() public {
        vm.warp(1_800_000_000);
        usd = new Dollar(6);
        usd18 = new Dollar(18);
        address[] memory list = new address[](2);
        list[0] = address(usd);
        list[1] = address(usd18);
        pay = new FanbasePayment(makeAddr("admin"), collector, list);
        handler = new PaymentHandler(pay, usd, usd18, makeAddr("admin"));
        targetContract(address(handler));
    }

    /// the collector got exactly the sum of all prices, the contract holds nothing
    function invariant_money() public view {
        assertEq(usd.balanceOf(collector), handler.paid(0));
        assertEq(usd18.balanceOf(collector), handler.paid(1));
        assertEq(usd.balanceOf(address(pay)) + usd18.balanceOf(address(pay)), 0);
    }

    /// plan, expiry and key of every user are only what the user paid for
    function invariant_subscriptions() public view {
        for (uint256 i = 0; i < 3; i++) {
            address user = handler.users(i);
            bytes32 key = handler.key(user);
            assertEq(pay.userToExpiry(user), handler.expiry(user));
            if (key == bytes32(0)) continue;
            assertEq(pay.getHashTokenToPlan(key), handler.plan(user));
            assertEq(pay.verifyHashKey(key), block.timestamp < handler.expiry(user));
        }
    }
}

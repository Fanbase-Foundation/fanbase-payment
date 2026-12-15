// SPDX-License-Identifier: MIT
// Fanbase tariff payment. A wallet pays for a plan in a dollar stablecoin, the money goes straight
// to the collector, the contract keeps the plan, the expiry, the key and the domain of the wallet.
// The payment follows Farcaster TierRegistry, the term follows Unlock `_extendKey` and ERC-5643.
// The owner (the Timelock) sets prices, tokens and the collector; it cannot touch subscriptions.
pragma solidity 0.8.18;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

contract FanbasePayment is Ownable {
    using SafeERC20 for IERC20;

    // plan numbers are those of the first FanbasePayment; 1 and 4 (Professional) are not sold
    uint8 public constant FREE = 0;
    uint8 public constant MONTHLY_ADVANCED = 2;
    uint8 public constant MONTHLY_ENTERPRISE = 3;
    uint8 public constant ANNUAL_ADVANCED = 5;
    uint8 public constant ANNUAL_ENTERPRISE = 6;

    address public collector;
    address[] private payableTokens;

    mapping(uint8 => uint256) public planToValue; // price in whole dollars
    mapping(uint8 => uint256) public planToDeadline; // term in seconds, 0 = no such plan
    mapping(address => uint8) public payableTokenToDecimal; // 0 = token not accepted

    mapping(address => uint8) public userToPlan;
    mapping(address => address) public userToPayableToken;
    mapping(address => uint256) public userToExpiry;

    mapping(address => bytes32) private userToHashToken;
    mapping(bytes32 => address) private hashTokenToUser;
    mapping(address => string) private userToDomain;

    event Subscribed(address indexed user, uint8 indexed plan, address indexed token, uint256 amount, uint256 expiry);
    event DomainChanged(address indexed user, string domain);
    event PlanValueChanged(uint8 indexed plan, uint256 value);
    event PayableTokenAdded(address indexed token, uint8 decimals);
    event PayableTokenRemoved(address indexed token);
    event CollectorChanged(address indexed collector);

    constructor(address admin, address collector_, address[] memory tokens) {
        require(admin != address(0), "zero admin");

        planToDeadline[FREE] = 365 days;
        planToDeadline[MONTHLY_ADVANCED] = 30 days;
        planToDeadline[MONTHLY_ENTERPRISE] = 30 days;
        planToDeadline[ANNUAL_ADVANCED] = 365 days;
        planToDeadline[ANNUAL_ENTERPRISE] = 365 days;

        _setPlanValue(MONTHLY_ADVANCED, 39);
        _setPlanValue(MONTHLY_ENTERPRISE, 59);
        _setPlanValue(ANNUAL_ADVANCED, 299);
        _setPlanValue(ANNUAL_ENTERPRISE, 499);

        _setCollector(collector_);
        for (uint256 i = 0; i < tokens.length; i++) _addPayableToken(tokens[i]);
        _transferOwnership(admin);
    }

    // ---- user ----

    /// @notice buys, renews or changes the plan of the caller and pays in `token`
    /// @return the key of the caller; it is made once and never changes
    function subscribe(uint8 plan, address token) external returns (bytes32) {
        return _subscribe(plan, token);
    }

    /// @notice renews the current plan in the token of the last payment
    function pay() external {
        _requireSubscribed();
        _subscribe(userToPlan[msg.sender], userToPayableToken[msg.sender]);
    }

    /// @notice changes the plan, paying its full price in the token of the last payment
    function changePlan(uint8 plan) external {
        _requireSubscribed();
        require(userToPlan[msg.sender] != plan, "can't change to current plan");
        _subscribe(plan, userToPayableToken[msg.sender]);
    }

    function registerDomain(string calldata domain) external {
        require(bytes(userToDomain[msg.sender]).length == 0, "domain already registered");
        _setDomain(domain);
    }

    function changeDomain(string calldata domain) external {
        string memory current = userToDomain[msg.sender];
        require(bytes(current).length > 0, "domain is not registered");
        require(keccak256(bytes(current)) != keccak256(bytes(domain)), "can't change to same domain");
        _setDomain(domain);
    }

    // ---- owner ----

    /// @param value price in whole dollars, for new payments only
    function setPlanValue(uint8 plan, uint256 value) external onlyOwner {
        _setPlanValue(plan, value);
    }

    /// @param token a stablecoin worth one dollar, without a transfer fee
    function addPayableToken(address token) external onlyOwner {
        _addPayableToken(token);
    }

    /// @notice stops new payments in `token`; what is already paid for stays
    function removePayableToken(address token) external onlyOwner {
        require(payableTokenToDecimal[token] > 0, "unregistered token");
        delete payableTokenToDecimal[token];
        uint256 last = payableTokens.length - 1;
        for (uint256 i = 0; i < last; i++) {
            if (payableTokens[i] == token) {
                payableTokens[i] = payableTokens[last];
                break;
            }
        }
        payableTokens.pop();
        emit PayableTokenRemoved(token);
    }

    function setCollector(address collector_) external onlyOwner {
        _setCollector(collector_);
    }

    // ---- views ----

    /// @notice true while the plan behind the key is paid for
    function verifyHashKey(bytes32 hashToken) external view returns (bool) {
        address user = hashTokenToUser[hashToken];
        require(user != address(0), "unregistered hash token");
        return block.timestamp < userToExpiry[user];
    }

    /// @notice the current plan behind the key, expired or not: check `verifyHashKey` first
    function getHashTokenToPlan(bytes32 hashToken) external view returns (uint8) {
        return userToPlan[hashTokenToUser[hashToken]];
    }

    function gethashTokenToDomain(bytes32 hashToken) external view returns (string memory) {
        return userToDomain[hashTokenToUser[hashToken]];
    }

    function getUserToDomain(address user) external view returns (string memory) {
        return userToDomain[user];
    }

    /// @notice the key of `signer`. The key is not a secret: the domain protects it, not this signature
    function getUserHashToken(
        bytes32 messageHash,
        bytes calldata signature,
        address signer
    ) external view returns (bytes32) {
        require(
            ECDSA.recover(ECDSA.toEthSignedMessageHash(messageHash), signature) == signer,
            "verification failed"
        );
        return userToHashToken[signer];
    }

    /// @notice start of the last paid term; plus `planToDeadline` of the plan it gives the expiry.
    /// After an early renewal it is in the future
    function getUserLastPayedTimestamp(address user) external view returns (uint256) {
        uint256 expiry = userToExpiry[user];
        return expiry == 0 ? 0 : expiry - planToDeadline[userToPlan[user]];
    }

    function getPayableTokens() external view returns (address[] memory) {
        return payableTokens;
    }

    // ---- internal ----

    function _subscribe(uint8 plan, address token) internal returns (bytes32 hashToken) {
        uint256 term = planToDeadline[plan];
        require(term > 0, "unknown plan");
        uint256 decimals = payableTokenToDecimal[token];
        require(decimals > 0, "unregistered token");

        // days of the same tier are kept, a change of the tier starts now
        uint256 start = block.timestamp;
        uint256 expiry = userToExpiry[msg.sender];
        if (expiry > start && _tier(userToPlan[msg.sender]) == _tier(plan)) start = expiry;
        expiry = start + term;

        userToPlan[msg.sender] = plan;
        userToPayableToken[msg.sender] = token;
        userToExpiry[msg.sender] = expiry;

        hashToken = userToHashToken[msg.sender];
        if (hashToken == bytes32(0)) {
            hashToken = keccak256(abi.encode(block.chainid, address(this), msg.sender));
            userToHashToken[msg.sender] = hashToken;
            hashTokenToUser[hashToken] = msg.sender;
        }

        uint256 amount = planToValue[plan] * 10 ** decimals;
        emit Subscribed(msg.sender, plan, token, amount, expiry);
        if (amount > 0) IERC20(token).safeTransferFrom(msg.sender, collector, amount);
    }

    /// @dev annual 5 and 6 are the same tiers as monthly 2 and 3
    function _tier(uint8 plan) internal pure returns (uint8) {
        return plan > 3 ? plan - 3 : plan;
    }

    function _requireSubscribed() internal view {
        require(userToHashToken[msg.sender] != bytes32(0), "unsubscribed user");
    }

    function _setDomain(string calldata domain) internal {
        _requireSubscribed();
        require(bytes(domain).length > 0, "empty domain");
        userToDomain[msg.sender] = domain;
        emit DomainChanged(msg.sender, domain);
    }

    function _setPlanValue(uint8 plan, uint256 value) internal {
        require(plan != FREE && planToDeadline[plan] > 0, "not a paid plan");
        require(value > 0, "zero price");
        planToValue[plan] = value;
        emit PlanValueChanged(plan, value);
    }

    function _addPayableToken(address token) internal {
        require(payableTokenToDecimal[token] == 0, "token already registered");
        uint8 decimals = IERC20Metadata(token).decimals();
        require(decimals > 0, "token without decimals");
        payableTokenToDecimal[token] = decimals;
        payableTokens.push(token);
        emit PayableTokenAdded(token, decimals);
    }

    function _setCollector(address collector_) internal {
        require(collector_ != address(0) && collector_ != address(this), "wrong collector");
        collector = collector_;
        emit CollectorChanged(collector_);
    }
}

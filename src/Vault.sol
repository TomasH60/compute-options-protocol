// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IVault} from "./interfaces/IVault.sol";
import "./Errors.sol" as Errors;

/// @notice Provider USDC balances and mint-time collateral, equal to premium times quantity.
/// @dev Only the market that locked collateral can credit it back to the provider.
contract Vault is IVault, ReentrancyGuard {
    using SafeERC20 for IERC20;
    mapping(address => uint256) public override availableBalance;
    mapping(address => uint256) public override lockedBalance;
    event Deposited(address indexed provider, uint256 amount);
    event Withdrawn(address indexed provider, uint256 amount);
    address public immutable USDC;
    address public immutable REGISTRY;

    struct Premium {
        address provider;
        uint256 amount;
    }
    mapping(address => bool) public override authorizedMarkets;
    mapping(address => mapping(uint256 => Premium)) public override lockedPremiums;
    uint256 public override totalLockedPremiums;
    event MarketAuthorized(address indexed market);
    event PremiumLocked(address indexed market, uint256 indexed positionId, address indexed provider, uint256 amount);
    event PremiumReleased(address indexed market, uint256 indexed positionId, address indexed provider, uint256 amount);

    constructor(address usdc_, address registry_) {
        if (usdc_ == address(0) || registry_ == address(0)) revert Errors.Unauthorized();
        USDC = usdc_;
        REGISTRY = registry_;
    }

    function authorizeMarket(address market) external override {
        if (msg.sender != REGISTRY) revert Errors.Unauthorized();
        if (market == address(0) || market.code.length == 0) revert Errors.InvalidMarket();
        authorizedMarkets[market] = true;
        emit MarketAuthorized(market);
    }

    function lockPremium(address provider, uint256 positionId, uint256 amount) external override {
        if (!authorizedMarkets[msg.sender]) revert Errors.Unauthorized();
        if (provider == address(0) || amount == 0) revert Errors.InvalidAmount();
        if (lockedPremiums[msg.sender][positionId].provider != address(0)) revert Errors.LockAlreadyExists();
        uint256 available = availableBalance[provider];
        if (available < amount) revert Errors.InsufficientAvailable(available, amount);
        availableBalance[provider] = available - amount;
        lockedPremiums[msg.sender][positionId] = Premium({provider: provider, amount: amount});
        totalLockedPremiums += amount;
        lockedBalance[provider] += amount;
        emit PremiumLocked(msg.sender, positionId, provider, amount);
    }

    function releasePremium(uint256 positionId, uint256 amount) external override {
        if (!authorizedMarkets[msg.sender]) revert Errors.Unauthorized();
        if (amount == 0) revert Errors.InvalidAmount();
        Premium storage premium = lockedPremiums[msg.sender][positionId];
        if (premium.provider == address(0)) revert Errors.LockNotFound();
        if (amount > premium.amount) revert Errors.InsufficientLocked(premium.amount, amount);

        premium.amount -= amount;
        totalLockedPremiums -= amount;
        lockedBalance[premium.provider] -= amount;
        availableBalance[premium.provider] += amount;
        emit PremiumReleased(msg.sender, positionId, premium.provider, amount);
    }

    function deposit(uint256 amount) external override nonReentrant {
        if (amount == 0) revert Errors.InvalidAmount();
        uint256 beforeBalance = IERC20(USDC).balanceOf(address(this));
        IERC20(USDC).safeTransferFrom(msg.sender, address(this), amount);
        if (IERC20(USDC).balanceOf(address(this)) - beforeBalance != amount) revert Errors.UnsupportedTokenBehavior();
        availableBalance[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function withdraw(uint256 amount) external override nonReentrant {
        if (amount == 0) revert Errors.InvalidAmount();
        uint256 available = availableBalance[msg.sender];
        if (available < amount) revert Errors.InsufficientAvailable(available, amount);
        availableBalance[msg.sender] = available - amount;
        IERC20(USDC).safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }
}

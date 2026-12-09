// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Provider balances and mint-time collateral determined by the premium, with no separate bond input.
interface IVault {
    function deposit(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function availableBalance(address provider) external view returns (uint256);
    function lockedBalance(address provider) external view returns (uint256);
    function authorizeMarket(address market) external;
    function authorizedMarkets(address market) external view returns (bool);
    function lockPremium(address provider, uint256 positionId, uint256 amount) external;
    function releasePremium(uint256 positionId, uint256 amount) external;
    function lockedPremiums(address market, uint256 positionId) external view returns (address provider, uint256 amount);
    function totalLockedPremiums() external view returns (uint256);
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/*//////////////////////////////////////////////////////////////
                         COMPUTE OPTION
//////////////////////////////////////////////////////////////*/

error InvalidStrikePrices();
error InvalidTokenId(uint256 tokenId);
error InvalidStrikeIndex(uint256 strikeIndex);
error InvalidSlotIndex(uint256 slotIndex);
error InvalidSlotSchedule();
error InvalidMintTerms();
error OptionExpired();
error OptionNotExpired();
error PositionNotFound(uint256 positionId);
error PositionAlreadyReleased(uint256 positionId);
error NoProviderPosition(uint256 tokenId);
error InsufficientExercisableOptions(uint256 tokenId, uint256 available, uint256 required);
error DirectOrderBookTransfer();
error InvalidAkashTenantAddress();
error InvalidAkashProviderAddress();
error ClaimNotFound(uint256 claimId);
error DeliverySlotNotEnded();
error DeliveryAlreadyConfirmed(uint256 claimId);
error InvalidDeploymentBinding();
error DeploymentAlreadyBound();
error DeploymentBindingTooLate();

/*//////////////////////////////////////////////////////////////
                      COMPUTE OPTION REGISTRY
//////////////////////////////////////////////////////////////*/

error InvalidUsdc();
error InvalidExpiry();
error OptionAlreadyExists(bytes32 key);
error InvalidOrderBook();
error OrderBookAlreadySet();
error OptionNotRegistered();

/*//////////////////////////////////////////////////////////////
                              VAULT
//////////////////////////////////////////////////////////////*/

error Unauthorized();
error InvalidAmount();
error InvalidMarket();
error UnsupportedTokenBehavior();
error InsufficientAvailable(uint256 available, uint256 required);
error LockAlreadyExists();
error LockNotFound();
error InsufficientLocked(uint256 locked, uint256 required);


// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC1155MetadataURI} from "@openzeppelin/contracts/token/ERC1155/extensions/IERC1155MetadataURI.sol";

interface IOptionSaleSettlement {
    function escrowOptions(address seller, uint256 tokenId, uint256 units) external returns (uint256 primaryUnits);

    function activateOptions(address seller, uint256 tokenId, uint256 units) external;

    function releaseOptions(address recipient, uint256 tokenId, uint256 units, uint256 primaryUnits) external;
}

/**
 * @title IComputeOption
 * @notice Interface for an RTX 5090 option market with immutable hour/strike offers priced at minting.
 */
interface IComputeOption is IERC1155MetadataURI, IOptionSaleSettlement {
    enum Grade {
        A,
        B,
        C
    }

    event OptionsMinted(
        uint256 indexed positionId, address indexed provider, uint256 indexed tokenId, uint256 units, uint256 premium
    );
    event OfferCreated(uint256 indexed tokenId, uint256 indexed slotIndex, uint256 strike);
    event OptionExercised(
        uint256 indexed claimId, uint256 indexed tokenId, address indexed exerciser, address provider
    );
    event DeploymentBound(
        uint256 indexed claimId, bytes32 indexed network, uint64 dseq, uint32 gseq, bytes32 manifestHash
    );

    /**
     * @notice Returns the GPU model represented by this contract.
     */
    function gpuModel() external pure returns (string memory);

    /**
     * @notice Returns the GPU VRAM size in gigabytes.
     */
    function gpuVramGb() external pure returns (uint16);

    /**
     * @notice Returns the duration of one option slot in seconds.
     */
    function slotDuration() external pure returns (uint256);

    /**
     * @notice Returns the number of scheduled hourly delivery slots.
     */
    function slotCount() external view returns (uint256);

    /**
     * @notice Identifies the market API version.
     */
    function marketVersion() external pure returns (uint256);

    /**
     * @notice Returns the number of distinct hour/strike offers minted so far.
     */
    function seriesCount() external view returns (uint256);

    /**
     * @notice Returns the supporting compute grade.
     */
    function grade() external view returns (Grade);

    /**
     * @notice Returns the shared exercise expiry before all delivery slots.
     */
    function expiry() external view returns (uint64);

    /**
     * @notice Returns the account that created this option market.
     */
    function creator() external view returns (address);

    /**
     * @notice Returns the USDC quote token checked by the order book during market registration.
     */
    function paymentToken() external view returns (address);

    /**
     * @notice Returns the vault that holds provider collateral determined by mint-time premiums for this market.
     */
    function premiumVault() external view returns (address);

    /**
     * @notice Returns the most recently allocated provider position ID.
     */
    function nextPositionId() external view returns (uint256);

    /// @notice Number of units acquired through a completed sale that the holder can exercise.
    function exercisableBalanceOf(address holder, uint256 tokenId) external view returns (uint256);

    /**
     * @notice Returns the provider obligation backing a mint position.
     */
    function mintPositions(uint256 positionId)
        external
        view
        returns (
            address provider,
            uint256 tokenId,
            uint256 units,
            uint256 initialPremium,
            uint256 assignedUnits,
            string memory akashProviderAddress
        );

    /**
     * @notice Returns the provider assignment, reference strike, both Akash addresses, and stored rate for an exercised option.
     * @dev The Akash rate is in uact per block scaled by 1e6.
     */
    function claims(uint256 claimId)
        external
        view
        returns (
            address exerciser,
            address provider,
            uint256 tokenId,
            uint256 positionId,
            uint256 strike,
            string memory akashTenantAddress,
            string memory akashProviderAddress,
            uint256 akashRateScaled
        );

    /**
     * @notice Returns the reference strike in USDC base units used to derive the Akash lease rate.
     */
    function strikePrice(uint256 tokenId) external view returns (uint256);

    /// @notice Returns the immutable Akash rate in uact per block scaled by 1e6.
    function akashRateScaled(uint256 tokenId) external view returns (uint256);

    /**
     * @notice Returns the UTC start of the given hourly slot.
     */
    function slotStart(uint256 tokenId) external view returns (uint256);

    /**
     * @notice Returns the UTC end of the given hourly slot.
     */
    function slotEnd(uint256 tokenId) external view returns (uint256);

    /**
     * @notice Returns the UTC end of the final scheduled delivery slot.
     */
    function deliveryEnd() external view returns (uint256);

    /// @notice Returns the start of a scheduled slot before any options have been minted.
    function slotStartAt(uint256 slotIndex) external view returns (uint256);

    /// @notice Returns the delivery slot backing an existing offer.
    function slotIndexOf(uint256 tokenId) external view returns (uint256);

    /// @notice Looks up an existing hour/strike offer without creating it.
    function offerFor(uint256 slotIndex, uint256 strike) external view returns (bool exists, uint256 tokenId);

    /**
     * @notice Mints options with a fixed strike and a provider's initial sale premium.
     * @param slotIndex Scheduled delivery hour.
     * @param strike Reference price per slot for Akash billing; later mints cannot alter existing balances' terms.
     * @param premium Premium per option; units times this amount is locked from the provider vault balance. Actual sales use order book prices.
     * @param units Number of matching configurations offered in parallel during this hour.
     * @param akashProviderAddress Public address of the Akash provider for this mint position.
     * @return tokenId Internal identifier for this hour/strike offer, reused for identical terms.
     * @return positionId Provider obligation backing this mint.
     */
    function mintOptions(
        uint256 slotIndex,
        uint256 strike,
        uint256 premium,
        uint256 units,
        string calldata akashProviderAddress
    ) external returns (uint256 tokenId, uint256 positionId);

    /**
     * @notice Burns one purchased option and assigns a sold unit without collecting the strike on the EVM.
     * @param tokenId Hourly slot to exercise before its deadline.
     * @param akashTenantAddress Public Akash wallet address for the deployment.
     * @return claimId Exercise claim ID unique across the registry's markets.
     */
    function exercise(uint256 tokenId, string calldata akashTenantAddress) external returns (uint256 claimId);

    /// @notice Binds an exercised claim to a deployment before its delivery slot starts.
    /// @param network Akash chain ID encoded as a null-padded UTF-8 bytes32.
    function bindDeployment(uint256 claimId, bytes32 network, uint64 dseq, uint32 gseq, bytes32 manifestHash) external;

    function deploymentBindings(uint256 claimId)
        external
        view
        returns (bytes32 network, uint64 dseq, uint32 gseq, bytes32 manifestHash);
}

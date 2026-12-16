// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {ERC1155Utils} from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Utils.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IComputeOption, IOptionSaleSettlement} from "./interfaces/IComputeOption.sol";
import {IVault} from "./interfaces/IVault.sol";
import "./Errors.sol" as Errors;
import {IGlobalOrderBook} from "./interfaces/IGlobalOrderBook.sol";

interface IOptionRegistry {
    function orderBook() external view returns (address);
    function allocateClaimId() external returns (uint256 claimId);
    function reserveDeployment(uint256 claimId, bytes32 network, string calldata tenant, uint64 dseq, uint32 gseq)
        external;
}

/**
 * @title ComputeOption
 * @notice ERC-1155 market for scheduled hourly RTX 5090 compute call options.
 * @dev Each token ID fixes an hourly slot and strike chosen at minting; quantities represent parallel configurations.
 */
contract ComputeOption is ERC1155, IComputeOption, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /*//////////////////////////////////////////////////////////////
                                CONSTANTS
    //////////////////////////////////////////////////////////////*/

    string private constant GPU_MODEL = "NVIDIA GeForce RTX 5090 Desktop";
    uint16 private constant GPU_VRAM_GB = 32;
    uint256 private constant SLOT_DURATION = 1 hours;
    uint256 private constant AKASH_REFERENCE_BLOCK_TIME = 6 seconds;
    uint256 private constant AKASH_RATE_SCALE = 1e6;

    struct MintPosition {
        address provider;
        uint256 tokenId;
        uint256 units;
        uint256 initialPremium;
        uint256 assignedUnits;
        string akashProviderAddress;
    }

    struct Claim {
        address exerciser;
        address provider;
        uint256 tokenId;
        uint256 positionId;
        uint256 strike;
        string akashTenantAddress;
        string akashProviderAddress;
        uint256 akashRateScaled;
    }

    struct DeploymentBinding {
        bytes32 network;
        uint64 dseq;
        uint32 gseq;
        bytes32 manifestHash;
    }

    struct PositionQueue {
        uint256[] ids;
        uint256 head;
    }

    struct SoldBatch {
        uint256 positionId;
        uint256 remaining;
    }

    struct SoldQueue {
        SoldBatch[] batches;
        uint256 head;
    }

    event DeliveryConfirmed(uint256 indexed claimId, address indexed provider);

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    Grade private immutable GRADE;
    uint64 private immutable EXPIRY;
    address private immutable CREATOR;
    address private immutable USDC;
    IVault private immutable VAULT;
    address private immutable REGISTRY;

    struct OptionTerms {
        uint256 slotIndex;
        uint256 strike;
        uint256 akashRateScaled;
    }

    OptionTerms[] private _terms;
    mapping(uint256 slotIndex => mapping(uint256 strike => uint256 idPlusOne)) private _offerIds;
    uint64[] private _slotStarts;
    uint256 public override nextPositionId;
    mapping(uint256 positionId => MintPosition) public override mintPositions;
    mapping(uint256 claimId => Claim) public override claims;
    mapping(address provider => mapping(uint256 tokenId => PositionQueue)) private _unsoldPositions;
    mapping(uint256 positionId => uint256 units) private _unsoldUnits;
    mapping(uint256 tokenId => SoldQueue) private _soldPositions;
    mapping(address holder => mapping(uint256 tokenId => uint256 units)) public override exercisableBalanceOf;
    mapping(uint256 positionId => uint256 units) public burnedUnits;
    mapping(uint256 claimId => bool confirmed) public deliveryConfirmed;
    mapping(uint256 claimId => DeploymentBinding) public override deploymentBindings;

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Initializes the market's fixed terms and ERC-1155 metadata URI.
     * @param grade_ Supporting compute grade.
     * @param expiry_ Shared exercise expiry before every delivery slot.
     * @param creator_ Account that created the option market.
     * @param usdc_ USDC token used for strike prices and order book quotes.
     * @param vault_ Vault authorized to lock provider USDC for this market.
     * @param slotStarts_ Strictly increasing, nonoverlapping starts for one-hour slots after expiry.
     * @param metadataUri_ ERC-1155 metadata URI, optionally containing `{id}`.
     */
    constructor(
        Grade grade_,
        uint64 expiry_,
        address creator_,
        address usdc_,
        address vault_,
        uint64[] memory slotStarts_,
        string memory metadataUri_
    ) ERC1155(metadataUri_) {
        if (slotStarts_.length == 0) revert Errors.InvalidSlotSchedule();
        uint256 previousEnd = expiry_;
        for (uint256 i; i < slotStarts_.length; ++i) {
            if (uint256(slotStarts_[i]) <= previousEnd) revert Errors.InvalidSlotSchedule();
            previousEnd = uint256(slotStarts_[i]) + SLOT_DURATION - 1;
        }

        REGISTRY = msg.sender;
        GRADE = grade_;
        EXPIRY = expiry_;
        CREATOR = creator_;
        USDC = usdc_;
        VAULT = IVault(vault_);
        _slotStarts = slotStarts_;
    }

    /*//////////////////////////////////////////////////////////////
                              VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Reports support for the compute option interface and inherited ERC-1155 interfaces.
     */
    function supportsInterface(bytes4 interfaceId) public view override(ERC1155, IERC165) returns (bool) {
        return interfaceId == type(IComputeOption).interfaceId || interfaceId == type(IOptionSaleSettlement).interfaceId
            || super.supportsInterface(interfaceId);
    }

    /**
     * @inheritdoc IComputeOption
     */
    function gpuModel() external pure override returns (string memory) {
        return GPU_MODEL;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function gpuVramGb() external pure override returns (uint16) {
        return GPU_VRAM_GB;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function slotDuration() external pure override returns (uint256) {
        return SLOT_DURATION;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function slotCount() external view override returns (uint256) {
        return _slotStarts.length;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function marketVersion() external pure override returns (uint256) {
        return 12;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function seriesCount() external view override returns (uint256) {
        return _terms.length;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function grade() external view override returns (Grade) {
        return GRADE;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function expiry() external view override returns (uint64) {
        return EXPIRY;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function creator() external view override returns (address) {
        return CREATOR;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function paymentToken() external view override returns (address) {
        return USDC;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function premiumVault() external view override returns (address) {
        return address(VAULT);
    }

    /**
     * @inheritdoc IComputeOption
     */
    function strikePrice(uint256 tokenId) external view override returns (uint256) {
        if (tokenId >= _terms.length) revert Errors.InvalidTokenId(tokenId);
        return _terms[tokenId].strike;
    }

    /// @inheritdoc IComputeOption
    function akashRateScaled(uint256 tokenId) external view override returns (uint256) {
        if (tokenId >= _terms.length) revert Errors.InvalidTokenId(tokenId);
        return _terms[tokenId].akashRateScaled;
    }

    /// @inheritdoc IComputeOption
    function slotStartAt(uint256 slotIndex) public view override returns (uint256) {
        if (slotIndex >= _slotStarts.length) revert Errors.InvalidSlotIndex(slotIndex);
        return _slotStarts[slotIndex];
    }

    /// @inheritdoc IComputeOption
    function slotIndexOf(uint256 tokenId) external view override returns (uint256) {
        if (tokenId >= _terms.length) revert Errors.InvalidTokenId(tokenId);
        return _terms[tokenId].slotIndex;
    }

    /// @inheritdoc IComputeOption
    function offerFor(uint256 slotIndex, uint256 strike) external view override returns (bool exists, uint256 tokenId) {
        uint256 value = _offerIds[slotIndex][strike];
        return value == 0 ? (false, 0) : (true, value - 1);
    }

    /**
     * @inheritdoc IComputeOption
     */
    function slotStart(uint256 tokenId) public view override returns (uint256) {
        if (tokenId >= _terms.length) revert Errors.InvalidTokenId(tokenId);
        return _slotStarts[_terms[tokenId].slotIndex];
    }

    /**
     * @inheritdoc IComputeOption
     */
    function slotEnd(uint256 tokenId) external view override returns (uint256) {
        return slotStart(tokenId) + SLOT_DURATION;
    }

    /**
     * @inheritdoc IComputeOption
     */
    function deliveryEnd() external view override returns (uint256) {
        return uint256(_slotStarts[_slotStarts.length - 1]) + SLOT_DURATION;
    }

    /*//////////////////////////////////////////////////////////////
                             MAIN FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /**
     * @inheritdoc IComputeOption
     */
    function mintOptions(
        uint256 slotIndex,
        uint256 strike,
        uint256 premium,
        uint256 units,
        string calldata akashProviderAddress
    ) external override nonReentrant returns (uint256 tokenId, uint256 positionId) {
        if (block.timestamp >= EXPIRY) revert Errors.OptionExpired();
        if (slotIndex >= _slotStarts.length) revert Errors.InvalidSlotIndex(slotIndex);
        if (units == 0 || strike == 0 || premium == 0) revert Errors.InvalidMintTerms();
        if (!_isValidAkashAddress(akashProviderAddress)) revert Errors.InvalidAkashProviderAddress();
        uint256 value = _offerIds[slotIndex][strike];
        if (value == 0) {
            tokenId = _terms.length;
            // At pricing parity, one USDC base unit corresponds to one uact.
            uint256 rate = Math.mulDiv(strike, AKASH_RATE_SCALE, SLOT_DURATION / AKASH_REFERENCE_BLOCK_TIME);
            _terms.push(OptionTerms({slotIndex: slotIndex, strike: strike, akashRateScaled: rate}));
            _offerIds[slotIndex][strike] = tokenId + 1;
            address book = IOptionRegistry(REGISTRY).orderBook();
            if (book != address(0)) IGlobalOrderBook(book).registerOffer(tokenId);
            emit OfferCreated(tokenId, slotIndex, strike);
        } else {
            tokenId = value - 1;
        }

        positionId = ++nextPositionId;
        VAULT.lockPremium(msg.sender, positionId, units * premium);
        mintPositions[positionId] = MintPosition({
            provider: msg.sender,
            tokenId: tokenId,
            units: units,
            initialPremium: premium,
            assignedUnits: 0,
            akashProviderAddress: akashProviderAddress
        });
        _unsoldPositions[msg.sender][tokenId].ids.push(positionId);
        _unsoldUnits[positionId] = units;
        _mint(msg.sender, tokenId, units, "");
        emit OptionsMinted(positionId, msg.sender, tokenId, units, premium);
    }

    /// @dev Escrows purchased units first when a seller holds both purchased and minted units.
    function escrowOptions(address seller, uint256 tokenId, uint256 units)
        external
        override
        nonReentrant
        returns (uint256 primaryUnits)
    {
        _requireOrderBook();
        _checkAuthorized(msg.sender, seller);
        uint256 active = exercisableBalanceOf[seller][tokenId];
        uint256 resaleUnits = active < units ? active : units;
        _moveExercisable(seller, msg.sender, tokenId, resaleUnits);
        _transferEscrow(seller, msg.sender, tokenId, units);
        return units - resaleUnits;
    }

    /// @dev Only the book can add units, after matching an escrowed primary sale.
    function activateOptions(address seller, uint256 tokenId, uint256 units) external override nonReentrant {
        _requireOrderBook();
        uint256 active = exercisableBalanceOf[msg.sender][tokenId];
        if (units > balanceOf(msg.sender, tokenId) - active) revert Errors.NoProviderPosition(tokenId);
        _consumeUnsold(seller, tokenId, units, true);
        exercisableBalanceOf[msg.sender][tokenId] = active + units;
    }

    /// @dev A cancellation may return unsold units. A filled order releases only purchased units.
    function releaseOptions(address recipient, uint256 tokenId, uint256 units, uint256 primaryUnits)
        external
        override
        nonReentrant
    {
        _requireOrderBook();
        if (primaryUnits > balanceOf(msg.sender, tokenId) - exercisableBalanceOf[msg.sender][tokenId]) {
            revert Errors.NoProviderPosition(tokenId);
        }
        _moveExercisable(msg.sender, recipient, tokenId, units - primaryUnits);
        _transferEscrow(msg.sender, recipient, tokenId, units);
    }

    /// @dev The registry authenticates the wallet by passing its caller as holder.
    function burnFromRegistry(address holder, uint256 tokenId, uint256 units) external nonReentrant {
        if (msg.sender != REGISTRY) revert Errors.Unauthorized();
        if (tokenId >= _terms.length) revert Errors.InvalidTokenId(tokenId);
        if (units == 0) revert Errors.InvalidAmount();
        uint256 unsold = balanceOf(holder, tokenId) - exercisableBalanceOf[holder][tokenId];
        _burn(holder, tokenId, units);
        uint256 unsoldToBurn = unsold < units ? unsold : units;
        _consumeUnsold(holder, tokenId, unsoldToBurn, false);
        uint256 soldToBurn = units - unsoldToBurn;
        exercisableBalanceOf[holder][tokenId] -= soldToBurn;
        while (soldToBurn != 0) {
            (uint256 positionId, uint256 quantity) = _consumeSold(tokenId, soldToBurn);
            _releaseBurned(positionId, quantity);
            soldToBurn -= quantity;
        }
    }

    /**
     * @inheritdoc IComputeOption
     */
    function exercise(uint256 tokenId, string calldata akashTenantAddress)
        external
        override
        nonReentrant
        returns (uint256 claimId)
    {
        if (block.timestamp >= EXPIRY) revert Errors.OptionExpired();
        uint256 count = _terms.length;
        if (tokenId >= count) revert Errors.InvalidTokenId(tokenId);
        if (!_isValidAkashAddress(akashTenantAddress)) revert Errors.InvalidAkashTenantAddress();

        uint256 active = exercisableBalanceOf[msg.sender][tokenId];
        if (active == 0) revert Errors.InsufficientExercisableOptions(tokenId, active, 1);
        exercisableBalanceOf[msg.sender][tokenId] = active - 1;
        (uint256 positionId,) = _consumeSold(tokenId, 1);
        MintPosition storage position = mintPositions[positionId];
        position.assignedUnits += 1;

        uint256 strike = _terms[tokenId].strike;
        _burn(msg.sender, tokenId, 1);
        IERC20 payment = IERC20(USDC);
        uint256 balanceBefore = payment.balanceOf(address(this));
        payment.safeTransferFrom(msg.sender, address(this), strike);
        if (payment.balanceOf(address(this)) - balanceBefore != strike) revert Errors.UnsupportedTokenBehavior();

        claimId = IOptionRegistry(REGISTRY).allocateClaimId();
        claims[claimId] = Claim({
            exerciser: msg.sender,
            provider: position.provider,
            tokenId: tokenId,
            positionId: positionId,
            strike: strike,
            akashTenantAddress: akashTenantAddress,
            akashProviderAddress: position.akashProviderAddress,
            akashRateScaled: _terms[tokenId].akashRateScaled
        });
        emit OptionExercised(claimId, tokenId, msg.sender, position.provider);
    }

    /// @inheritdoc IComputeOption
    function bindDeployment(uint256 claimId, bytes32 network, uint64 dseq, uint32 gseq, bytes32 manifestHash)
        external
        override
        nonReentrant
    {
        Claim storage claim = claims[claimId];
        if (claim.exerciser == address(0)) revert Errors.ClaimNotFound(claimId);
        if (msg.sender != claim.exerciser) revert Errors.Unauthorized();
        if (deploymentBindings[claimId].dseq != 0) revert Errors.DeploymentAlreadyBound();
        if (block.timestamp >= slotStart(claim.tokenId)) revert Errors.DeploymentBindingTooLate();
        if (!_isValidAkashNetwork(network) || dseq == 0 || gseq == 0 || manifestHash == bytes32(0)) {
            revert Errors.InvalidDeploymentBinding();
        }

        IOptionRegistry(REGISTRY).reserveDeployment(claimId, network, claim.akashTenantAddress, dseq, gseq);
        deploymentBindings[claimId] =
            DeploymentBinding({network: network, dseq: dseq, gseq: gseq, manifestHash: manifestHash});
        emit DeploymentBound(claimId, network, dseq, gseq, manifestHash);
    }

    function _isValidAkashNetwork(bytes32 network) private pure returns (bool) {
        if (network[0] == 0 || network[31] != 0) return false;
        bool padding;
        for (uint256 i; i < 31; ++i) {
            uint8 character = uint8(network[i]);
            if (character == 0) {
                padding = true;
            } else if (
                padding
                    || !(character >= 48
                        && character <= 57
                        || character >= 65
                        && character <= 90
                        || character >= 97
                        && character <= 122
                        || character == 45
                        || character == 46
                        || character == 95)
            ) {
                return false;
            }
        }
        return true;
    }

    /// @notice Validate a canonical lowercase Bech32 Akash account address (20-byte payload).
    function isValidAkashTenantAddress(string calldata tenantAddress) external pure returns (bool) {
        return _isValidAkashAddress(tenantAddress);
    }

    /// @notice Validate a public Akash provider address before submitting a mint.
    function isValidAkashProviderAddress(string calldata providerAddress) external pure returns (bool) {
        return _isValidAkashAddress(providerAddress);
    }

    function _isValidAkashAddress(string calldata accountAddress) private pure returns (bool) {
        bytes calldata value = bytes(accountAddress);
        if (value.length != 44 || bytes6(value[:6]) != bytes6("akash1")) return false;

        bytes memory alphabet = "qpzry9x8gf2tvdw0s3jn54khce6mua7l";
        // BIP-173 polymod over the expanded "akash" prefix, then the payload and checksum.
        uint32 checksum = 1;
        for (uint256 i; i < 5; ++i) {
            checksum = _bech32Step(checksum, uint8(value[i]) >> 5);
        }
        checksum = _bech32Step(checksum, 0);
        for (uint256 i; i < 5; ++i) {
            checksum = _bech32Step(checksum, uint8(value[i]) & 31);
        }
        for (uint256 i = 6; i < value.length; ++i) {
            uint8 digit;
            while (digit < 32 && alphabet[digit] != value[i]) ++digit;
            if (digit == 32) return false;
            checksum = _bech32Step(checksum, digit);
        }
        return checksum == 1;
    }

    function _bech32Step(uint32 checksum, uint8 digit) private pure returns (uint32) {
        uint32 high = checksum >> 25;
        checksum = ((checksum & 0x1ffffff) << 5) ^ digit;
        if (high & 1 != 0) checksum ^= 0x3b6a57b2;
        if (high & 2 != 0) checksum ^= 0x26508e6d;
        if (high & 4 != 0) checksum ^= 0x1ea119fa;
        if (high & 8 != 0) checksum ^= 0x3d4233dd;
        if (high & 16 != 0) checksum ^= 0x2a1462b3;
        return checksum;
    }

    /// @notice The exerciser confirms successful delivery after the slot ends.
    /// @dev Releases one unit of mint collateral and pays the claim's escrowed strike.
    function confirmDelivery(uint256 claimId) external nonReentrant {
        Claim storage claim = claims[claimId];
        if (claim.exerciser == address(0)) revert Errors.ClaimNotFound(claimId);
        if (msg.sender != claim.exerciser) revert Errors.Unauthorized();
        if (deliveryConfirmed[claimId]) revert Errors.DeliveryAlreadyConfirmed(claimId);
        if (block.timestamp < slotStart(claim.tokenId) + SLOT_DURATION) revert Errors.DeliverySlotNotEnded();

        deliveryConfirmed[claimId] = true;
        VAULT.releasePremium(claim.positionId, mintPositions[claim.positionId].initialPremium);
        IERC20(USDC).safeTransfer(claim.provider, claim.strike);
        emit DeliveryConfirmed(claimId, claim.provider);
    }

    function _requireOrderBook() private view {
        if (msg.sender != IOptionRegistry(REGISTRY).orderBook()) revert Errors.Unauthorized();
    }

    function _transferEscrow(address from, address to, uint256 tokenId, uint256 units) private {
        if (from == address(0)) revert ERC1155InvalidSender(from);
        if (to == address(0)) revert ERC1155InvalidReceiver(to);
        uint256[] memory ids = new uint256[](1);
        uint256[] memory values = new uint256[](1);
        ids[0] = tokenId;
        values[0] = units;
        super._update(from, to, ids, values);
        ERC1155Utils.checkOnERC1155Received(msg.sender, from, to, tokenId, units, "");
    }

    function _update(address from, address to, uint256[] memory ids, uint256[] memory values) internal override {
        super._update(from, to, ids, values);
        if (from == address(0) || to == address(0) || from == to) return;
        address book = IOptionRegistry(REGISTRY).orderBook();
        if (from == book || to == book) revert Errors.DirectOrderBookTransfer();
        for (uint256 i; i < ids.length; ++i) {
            _moveExercisable(from, to, ids[i], values[i]);
        }
    }

    function _moveExercisable(address from, address to, uint256 tokenId, uint256 units) private {
        if (units == 0) return;
        uint256 available = exercisableBalanceOf[from][tokenId];
        if (units > available) revert Errors.InsufficientExercisableOptions(tokenId, available, units);
        exercisableBalanceOf[from][tokenId] = available - units;
        exercisableBalanceOf[to][tokenId] += units;
    }

    function _consumeUnsold(address seller, uint256 tokenId, uint256 remaining, bool sold) private {
        PositionQueue storage queue = _unsoldPositions[seller][tokenId];
        while (remaining != 0) {
            if (queue.head == queue.ids.length) revert Errors.NoProviderPosition(tokenId);
            uint256 positionId = queue.ids[queue.head];
            uint256 available = _unsoldUnits[positionId];
            uint256 quantity = remaining < available ? remaining : available;
            _unsoldUnits[positionId] = available - quantity;
            if (quantity == available) ++queue.head;
            if (sold) {
                _soldPositions[tokenId].batches.push(SoldBatch({positionId: positionId, remaining: quantity}));
            } else {
                _releaseBurned(positionId, quantity);
            }
            remaining -= quantity;
        }
    }

    function _consumeSold(uint256 tokenId, uint256 units) private returns (uint256 positionId, uint256 quantity) {
        SoldQueue storage queue = _soldPositions[tokenId];
        if (queue.head == queue.batches.length) revert Errors.NoProviderPosition(tokenId);
        SoldBatch storage batch = queue.batches[queue.head];
        positionId = batch.positionId;
        quantity = units < batch.remaining ? units : batch.remaining;
        batch.remaining -= quantity;
        if (batch.remaining == 0) ++queue.head;
    }

    function _releaseBurned(uint256 positionId, uint256 quantity) private {
        burnedUnits[positionId] += quantity;
        VAULT.releasePremium(positionId, quantity * mintPositions[positionId].initialPremium);
    }
}

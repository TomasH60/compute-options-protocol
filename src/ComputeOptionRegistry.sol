// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IComputeOption} from "./interfaces/IComputeOption.sol";
import {ComputeOption} from "./ComputeOption.sol";
import {Vault} from "./Vault.sol";
import {IGlobalOrderBook} from "./interfaces/IGlobalOrderBook.sol";
import "./Errors.sol" as Errors;

/**
 * @title ComputeOptionRegistry
 * @notice Creates RTX 5090 option markets for caller-selected expiries and delivery slots.
 */
contract ComputeOptionRegistry {
    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    event ComputeOptionCreated(
        IComputeOption.Grade indexed grade, uint64 indexed expiry, address indexed option, address creator
    );
    event OrderBookConfigured(address indexed orderBook);

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    address public immutable USDC;
    Vault public immutable VAULT;
    address public immutable OWNER;
    address public orderBook;
    uint256 public claimCount;

    mapping(bytes32 key => address option) public optionForTerms;
    mapping(address option => bool registered) public isOption;
    mapping(uint256 claimId => address market) public claimMarket;
    mapping(bytes32 deploymentKey => uint256 claimId) private _deploymentClaims;
    address[] public options;

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Sets the USDC token used by every market created by this registry.
     * @param usdc_ USDC contract address on the deployment chain.
     */
    constructor(address usdc_) {
        if (usdc_ == address(0) || usdc_.code.length == 0) revert Errors.InvalidUsdc();
        USDC = usdc_;
        OWNER = msg.sender;
        VAULT = new Vault(usdc_, address(this));
    }

    /// @notice Version 10 makes primary sale fills eligible for exercise.
    function marketVersion() external pure returns (uint256) {
        return 10;
    }

    /*//////////////////////////////////////////////////////////////
                             MAIN FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Connects the one protocol-wide order book. Existing markets can be registered separately.
     */
    function setOrderBook(address book) external {
        if (msg.sender != OWNER) revert Errors.Unauthorized();
        if (orderBook != address(0)) revert Errors.OrderBookAlreadySet();
        if (book.code.length == 0) revert Errors.InvalidOrderBook();
        IGlobalOrderBook candidate = IGlobalOrderBook(book);
        if (candidate.registry() != address(this) || candidate.quoteToken() != USDC || candidate.bookVersion() < 6) {
            revert Errors.InvalidOrderBook();
        }
        orderBook = book;
        emit OrderBookConfigured(book);
    }

    /**
     * @notice Registers a market created before the order book was connected.
     */
    function registerExistingOption(address option) external {
        if (msg.sender != OWNER) revert Errors.Unauthorized();
        if (!isOption[option]) revert Errors.OptionNotRegistered();
        if (orderBook == address(0)) revert Errors.InvalidOrderBook();
        IGlobalOrderBook(orderBook).registerMarket(option, IComputeOption(option).expiry());
    }

    /**
     * @notice Creates a market with unique grade, expiry, and delivery slots.
     * @param grade Supporting compute grade for this market.
     * @param expiry Future exercise deadline before every delivery slot.
     * @param slotStarts Strictly increasing, nonoverlapping one-hour slot starts after expiry.
     * @param metadataURI ERC-1155 metadata URI, optionally containing `{id}`.
     * @return option Address of the deployed option market.
     */
    function createOption(
        IComputeOption.Grade grade,
        uint64 expiry,
        uint64[] calldata slotStarts,
        string calldata metadataURI
    ) external returns (address option) {
        if (expiry <= block.timestamp) revert Errors.InvalidExpiry();
        bytes32 key = _optionKey(grade, expiry, slotStarts);
        if (optionForTerms[key] != address(0)) revert Errors.OptionAlreadyExists(key);

        option = address(new ComputeOption(grade, expiry, msg.sender, USDC, address(VAULT), slotStarts, metadataURI));
        VAULT.authorizeMarket(option);
        optionForTerms[key] = option;
        isOption[option] = true;
        options.push(option);

        if (orderBook != address(0)) {
            IGlobalOrderBook(orderBook).registerMarket(option, expiry);
        }

        emit ComputeOptionCreated(grade, expiry, option, msg.sender);
    }

    /// @notice Permanently burns units from the caller's wallet in a registered market.
    /// @dev Each burned unit releases its backing mint collateral to the provider.
    function burnOptions(address option, uint256 tokenId, uint256 units) external {
        if (!isOption[option]) revert Errors.OptionNotRegistered();
        ComputeOption(option).burnFromRegistry(msg.sender, tokenId, units);
    }

    /// @notice Allocates a registry-wide claim ID to the calling market.
    function allocateClaimId() external returns (uint256 claimId) {
        if (!isOption[msg.sender]) revert Errors.OptionNotRegistered();
        claimId = ++claimCount;
        claimMarket[claimId] = msg.sender;
    }

    /// @notice Reserves an Akash deployment group for its claim across all markets in this registry.
    function reserveDeployment(uint256 claimId, bytes32 network, string calldata tenant, uint64 dseq, uint32 gseq)
        external
    {
        if (claimMarket[claimId] != msg.sender) revert Errors.OptionNotRegistered();
        bytes32 key = keccak256(abi.encode(network, tenant, dseq, gseq));
        if (_deploymentClaims[key] != 0) revert Errors.DeploymentAlreadyBound();
        _deploymentClaims[key] = claimId;
    }

    function claimForDeployment(bytes32 network, string calldata tenant, uint64 dseq, uint32 gseq)
        external
        view
        returns (uint256)
    {
        return _deploymentClaims[keccak256(abi.encode(network, tenant, dseq, gseq))];
    }

    /*//////////////////////////////////////////////////////////////
                              VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Returns the number of markets deployed by this registry.
     */
    function optionCount() external view returns (uint256) {
        return options.length;
    }

    /**
     * @notice Returns the lookup key for an option market's economic terms.
     */
    function optionKey(IComputeOption.Grade grade, uint64 expiry, uint64[] calldata slotStarts)
        external
        pure
        returns (bytes32)
    {
        return _optionKey(grade, expiry, slotStarts);
    }

    function _optionKey(IComputeOption.Grade grade, uint64 expiry, uint64[] calldata slotStarts)
        private
        pure
        returns (bytes32)
    {
        bytes memory terms = abi.encode(grade, expiry, slotStarts);
        bytes32 key;
        assembly ("memory-safe") {
            key := keccak256(add(terms, 0x20), mload(terms))
        }
        return key;
    }
}

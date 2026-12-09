// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC1155Holder} from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";
import {IComputeOption} from "../src/interfaces/IComputeOption.sol";
import {IGlobalOrderBook} from "../src/interfaces/IGlobalOrderBook.sol";

/// @dev Exercises the market callbacks in Foundry without deploying the separate order book project.
contract MockOrderBook is IGlobalOrderBook, ERC1155Holder {
    address public immutable registry;
    address public immutable quoteToken;
    address public lastOption;
    uint64 public lastTradingEnd;

    constructor(address registry_, address quoteToken_) {
        registry = registry_;
        quoteToken = quoteToken_;
    }

    function bookVersion() external pure returns (uint256) {
        return 6;
    }

    function registerOffer(uint256) external {}

    function registerMarket(address option, uint64 tradingEnd) external {
        require(msg.sender == registry, "registry only");
        lastOption = option;
        lastTradingEnd = tradingEnd;
    }

    function fillSale(IComputeOption market, address buyer, uint256 tokenId, uint256 units) external {
        uint256 primary = market.escrowOptions(msg.sender, tokenId, units);
        if (primary != 0) market.activateOptions(msg.sender, tokenId, primary);
        market.releaseOptions(buyer, tokenId, units, 0);
    }
}

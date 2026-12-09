// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IGlobalOrderBook {
    function bookVersion() external view returns (uint256);

    function registry() external view returns (address);

    function quoteToken() external view returns (address);

    function registerOffer(uint256 tokenId) external;

    function registerMarket(address option, uint64 tradingEnd) external;
}

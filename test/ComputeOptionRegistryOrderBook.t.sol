// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ComputeOptionRegistry} from "../src/ComputeOptionRegistry.sol";
import {IComputeOption} from "../src/interfaces/IComputeOption.sol";
import {MockOrderBook} from "../script/MockOrderBook.sol";
import {MockUSDC} from "../script/MockUSDC.sol";

contract ComputeOptionRegistryOrderBookTest is Test {
    MockUSDC private usdc;
    ComputeOptionRegistry private registry;
    MockOrderBook private book;

    function setUp() public {
        vm.warp(1_000);
        usdc = new MockUSDC();
        registry = new ComputeOptionRegistry(address(usdc));
        book = new MockOrderBook(address(registry), address(usdc));
    }

    function testNewMarketRegistersWithGlobalBook() public {
        registry.setOrderBook(address(book));
        address option = _createOption(2_000);
        assertTrue(registry.isOption(option));
        assertEq(book.lastOption(), option);
        assertEq(book.lastTradingEnd(), 2_000);
    }

    function testExistingMarketCanBeRegistered() public {
        address option = _createOption(2_000);
        registry.setOrderBook(address(book));
        registry.registerExistingOption(option);
        assertEq(book.lastOption(), option);
    }

    function testCannotReplaceGlobalBook() public {
        registry.setOrderBook(address(book));
        vm.expectRevert();
        registry.setOrderBook(address(book));
    }

    function _createOption(uint64 expiry) private returns (address) {
        uint64[] memory slots = new uint64[](1);
        slots[0] = expiry + 3_600;
        return registry.createOption(IComputeOption.Grade.A, expiry, slots, "");
    }
}

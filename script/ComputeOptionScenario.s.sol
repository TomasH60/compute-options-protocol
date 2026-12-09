// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {ComputeOptionRegistry} from "../src/ComputeOptionRegistry.sol";
import {ComputeOption} from "../src/ComputeOption.sol";
import {IComputeOption} from "../src/interfaces/IComputeOption.sol";
import {MockOrderBook} from "./MockOrderBook.sol";
import {MockUSDC} from "./MockUSDC.sol";

abstract contract ComputeOptionScenario is Script {
    address internal constant PROVIDER = address(0xA11CE);
    string internal constant AKASH_PROVIDER = "akash1f667m5r37r6gchhc9jfr7enzl8fvswv7ae3jvj";
    string internal constant AKASH_TENANT = "akash1wxr49evm8hddnx9ujsdtd86gk46s7ejnccqfmy";
    address internal constant BUYER = address(0xB0B);
    uint256 internal constant STRIKE = 2_000_000;
    uint256 internal constant PREMIUM = 500_000;

    function scenario(bool exerciseOption) internal {
        MockUSDC coin = new MockUSDC();
        ComputeOptionRegistry registry = new ComputeOptionRegistry(address(coin));
        MockOrderBook book = new MockOrderBook(address(registry), address(coin));
        registry.setOrderBook(address(book));
        uint64 expiry = uint64(block.timestamp + 1 days);
        uint64[] memory slots = new uint64[](1);
        slots[0] = expiry + 1 hours;
        ComputeOption market = ComputeOption(registry.createOption(IComputeOption.Grade.A, expiry, slots, ""));
        coin.mint(PROVIDER, PREMIUM);
        vm.startPrank(PROVIDER);
        coin.approve(address(registry.VAULT()), PREMIUM);
        registry.VAULT().deposit(PREMIUM);
        (uint256 tokenId, uint256 positionId) = market.mintOptions(0, STRIKE, PREMIUM, 1, AKASH_PROVIDER);
        market.setApprovalForAll(address(book), true);
        book.fillSale(market, BUYER, tokenId, 1);
        vm.stopPrank();
        require(coin.balanceOf(PROVIDER) == 0, "provider funds were not deposited");
        coin.mint(BUYER, STRIKE + PREMIUM);
        vm.startPrank(BUYER);
        coin.transfer(PROVIDER, PREMIUM);
        if (exerciseOption) {
            coin.approve(address(market), STRIKE);
            market.exercise(tokenId, AKASH_TENANT);
        }
        vm.stopPrank();
        vm.warp(expiry + 2 days);
        (, uint256 locked) = registry.VAULT().lockedPremiums(address(market), positionId);
        require(locked == PREMIUM, "mint collateral must stay locked");
        require(coin.balanceOf(address(registry.VAULT())) == PREMIUM, "premium not funded");
        require(coin.balanceOf(PROVIDER) == PREMIUM, "provider did not receive the sale proceeds");
        console2.log("Provider collateral held pending delivery finalization:", locked);
        console2.log("Provider deposit required:", PREMIUM);
        console2.log("Exercised:", exerciseOption);
    }
}

contract ExerciseOptionScript is ComputeOptionScenario {
    function run() external {
        scenario(true);
    }
}

contract ExpireOptionScript is ComputeOptionScenario {
    function run() external {
        scenario(false);
    }
}

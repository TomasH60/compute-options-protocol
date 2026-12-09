// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {ComputeOptionRegistry} from "../src/ComputeOptionRegistry.sol";
import {MockUSDC} from "./MockUSDC.sol";

/**
 * @title ComputeOptionRegistryScript
 * @notice Deploys the registry and its shared vault, with mock USDC on local Anvil if needed.
 */
contract ComputeOptionRegistryScript is Script {
    /**
     * @notice Broadcasts the deployment and prints the addresses needed for later interactions.
     */
    function run() external {
        string memory configuredUsdc = vm.envOr("USDC_ADDRESS", string(""));
        address usdc;

        vm.startBroadcast();
        if (bytes(configuredUsdc).length == 0) {
            require(block.chainid == 31337, "USDC_ADDRESS required outside local Anvil");
            usdc = address(new MockUSDC());
        } else {
            usdc = vm.parseAddress(configuredUsdc);
        }
        ComputeOptionRegistry registry = new ComputeOptionRegistry(usdc);
        vm.stopBroadcast();

        console2.log("USDC:", usdc);
        console2.log("ComputeOptionRegistry:", address(registry));
        console2.log("Vault:", address(registry.VAULT()));
    }
}

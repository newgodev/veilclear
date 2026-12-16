// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Script, console2} from "forge-std/Script.sol";
import {VeilClear} from "../src/VeilClear.sol";

contract DeployVeilClear is Script {
    // Official Zama BSC Testnet (chainId 97) contracts
    address constant BSC_TESTNET_CUSDC_MOCK = 0xbD875FBC6048461f703691793049Da082CeF9e78;
    address constant BSC_TESTNET_USDC_MOCK = 0xf468c93b4f9c5fc72698d0674b7c5c61ced124dc;

    function run() external returns (VeilClear deployed) {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(pk);
        deployed = new VeilClear();
        vm.stopBroadcast();

        console2.log("VeilClear deployed at:", address(deployed));
        console2.log("Chain ID:", block.chainid);
        console2.log("Official BSC Testnet cUSDCMock:", BSC_TESTNET_CUSDC_MOCK);
        console2.log("Official BSC Testnet USDCMock:", BSC_TESTNET_USDC_MOCK);
    }
}

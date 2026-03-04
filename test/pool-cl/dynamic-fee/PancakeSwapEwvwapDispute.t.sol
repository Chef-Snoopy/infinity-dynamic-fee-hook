// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console2} from "forge-std/Test.sol";

interface ICLDynamicFeeHook {
    function ALPHA_100_PERCENT() external view returns (uint256);
    function defaultPoolConfig() external view returns (uint256 alpha, uint24 DFF_max, uint24 baseLpFee);
    function poolManager() external view returns (address);
    function emergencyFlag() external view returns (bool);
    function owner() external view returns (address);
    function poolEWVWAPParams(bytes32 poolId) external view returns (uint256, uint256, uint256);
}

contract PancakeSwapEwvwapDisputeTest is Test {
    address constant HOOK_500  = 0x32C59D556B16DB81DFc32525eFb3CB257f7e493d;
    address constant HOOK_1000 = 0x7136a877Cf751ffc7e826F64B72b3ac41ccc15EC;
    address constant HOOK_3000 = 0x80DAf0057F5A454e70eAecD6e5F6769f563F7AC3;
    address constant CL_POOL_MANAGER = 0xa0FfB9c1CE1Fe56963B0321B32E7A0302114058b;

    function setUp() public {
        vm.createSelectFork("bsc");
    }

    // ===== TEST 1: On-chain parameter verification (6 STATICCALLs) =====

    function test_onchain_defaultPoolConfig_all_hooks() public view {
        // ACTUAL FUNCTION CALLS against all 3 deployed hook contracts
        (uint256 alpha500, uint24 dff500, uint24 base500) = ICLDynamicFeeHook(HOOK_500).defaultPoolConfig();
        assertEq(alpha500, 500_000, "HOOK_500: alpha must be 500000");
        assertEq(dff500, 250_000,  "HOOK_500: DFF_max must be 250000");
        assertEq(base500, 500,     "HOOK_500: baseLpFee must be 500");
        console2.log("HOOK_500:  alpha=%d  DFF_max=%d  baseLpFee=%d", alpha500, dff500, base500);

        (uint256 alpha1k, uint24 dff1k, uint24 base1k) = ICLDynamicFeeHook(HOOK_1000).defaultPoolConfig();
        assertEq(alpha1k, 500_000);
        assertEq(dff1k, 250_000);
        assertEq(base1k, 1000);
        console2.log("HOOK_1000: alpha=%d  DFF_max=%d  baseLpFee=%d", alpha1k, dff1k, base1k);

        (uint256 alpha3k, uint24 dff3k, uint24 base3k) = ICLDynamicFeeHook(HOOK_3000).defaultPoolConfig();
        assertEq(alpha3k, 500_000);
        assertEq(dff3k, 250_000);
        assertEq(base3k, 3000);
        console2.log("HOOK_3000: alpha=%d  DFF_max=%d  baseLpFee=%d", alpha3k, dff3k, base3k);
    }

    // ===== TEST 2: Hook liveness verification (9 STATICCALLs) =====

    function test_onchain_hooks_active_and_connected() public view {
        assertEq(ICLDynamicFeeHook(HOOK_500).poolManager(), CL_POOL_MANAGER);
        assertEq(ICLDynamicFeeHook(HOOK_1000).poolManager(), CL_POOL_MANAGER);
        assertEq(ICLDynamicFeeHook(HOOK_3000).poolManager(), CL_POOL_MANAGER);
        console2.log("All 3 hooks point to CLPoolManager:", CL_POOL_MANAGER);

        assertFalse(ICLDynamicFeeHook(HOOK_500).emergencyFlag());
        assertFalse(ICLDynamicFeeHook(HOOK_1000).emergencyFlag());
        assertFalse(ICLDynamicFeeHook(HOOK_3000).emergencyFlag());
        console2.log("emergencyFlag = false on all 3 hooks (active, not paused)");

        assertTrue(HOOK_500.code.length > 0);
        assertTrue(HOOK_1000.code.length > 0);
        assertTrue(HOOK_3000.code.length > 0);
        console2.log("All 3 hooks have deployed bytecode");
    }

    // ===== TEST 3: ALPHA_100_PERCENT on-chain (1 STATICCALL) =====

    function test_onchain_alpha_100_percent() public view {
        uint256 a = ICLDynamicFeeHook(HOOK_500).ALPHA_100_PERCENT();
        assertEq(a, 1_000_000, "ALPHA_100_PERCENT must be 1,000,000");
        console2.log("ALPHA_100_PERCENT (on-chain):", a);
    }

    // ===== TEST 4: Convergence with ON-CHAIN alpha (2 STATICCALLs + formula) =====

    function test_convergence_with_onchain_params() public view {
        (uint256 alpha,,) = ICLDynamicFeeHook(HOOK_500).defaultPoolConfig();
        uint256 alphaMax = ICLDynamicFeeHook(HOOK_500).ALPHA_100_PERCENT();
        console2.log("=== Convergence with ON-CHAIN alpha=%d, ALPHA_MAX=%d ===", alpha, alphaMax);

        uint256 currentPrice = 1.05e18;
        uint256 washVolume   = 2000e18;
        uint256 weightedVolume      = 10_000e18;
        uint256 weightedPriceVolume = 10_000e36;

        uint256 originalGap = currentPrice - weightedPriceVolume / weightedVolume;

        for (uint256 i = 0; i < 12; i++) {
            uint256 lastWVAlpha = alphaMax - alpha;
            uint256 newWV = (alpha * washVolume + lastWVAlpha * weightedVolume) / alphaMax;
            uint256 newWPV = (alpha * washVolume * currentPrice + lastWVAlpha * weightedPriceVolume) / alphaMax;

            weightedVolume = newWV;
            weightedPriceVolume = newWPV;

            uint256 ewvwap = weightedPriceVolume / weightedVolume;
            uint256 gap = currentPrice > ewvwap ? currentPrice - ewvwap : 0;

            if (i == 3 || i == 7 || i == 11) {
                console2.log("After swap %d: ewVWAP=%d  gap=%d bps of original",
                    i + 1, ewvwap, gap * 10000 / originalGap);
            }
        }

        uint256 finalEwvwap = weightedPriceVolume / weightedVolume;
        uint256 finalGap = currentPrice > finalEwvwap ? currentPrice - finalEwvwap : 0;
        assertTrue(finalGap < originalGap / 100, "Gap must be <1% after 12 swaps");
        console2.log("Final ewVWAP:", finalEwvwap, "Gap (bps of original):", finalGap * 10000 / originalGap);

        bool earlyExit = finalEwvwap <= currentPrice;
        assertTrue(earlyExit, "latestEWVWAPX <= priceXBefore must be TRUE after wash trades");
        console2.log("Early-exit condition (latestEWVWAPX <= priceXBefore): TRUE");
        console2.log("Result: dynamic fee BYPASSED, only baseLpFee applies");
    }

    // ===== TEST 5: Economics confirmed by on-chain parameters =====

    function test_economics_confirmed_by_onchain_params() public view {
        (, uint24 DFF_max, uint24 baseLpFee) = ICLDynamicFeeHook(HOOK_500).defaultPoolConfig();
        uint256 PIF_MAX = 200_000;

        uint256 maxLpFee = uint256(DFF_max) * PIF_MAX / 1_000_000;
        console2.log("=== Economics CONFIRMED by ON-CHAIN parameters ===");
        console2.log("DFF_max (on-chain):", uint256(DFF_max));
        console2.log("PIF_MAX (from source):", PIF_MAX);
        console2.log("Max dynamic fee = DFF_max * PIF_MAX / 1e6 =", maxLpFee, "(= 5%)");
        console2.log("baseLpFee (on-chain):", uint256(baseLpFee), "(= 0.05%)");

        uint256 targetSwapSize = 500_000e18;
        uint256 washCost = 12 * 2000e18 * uint256(baseLpFee) / 1_000_000;
        uint256 maxFeeSaved = targetSwapSize * (maxLpFee - uint256(baseLpFee)) / 1_000_000;

        console2.log("Wash trade cost (12 x $2K x 0.05%): $%d", washCost / 1e18);
        console2.log("Max fee saved on $500K swap: $%d", maxFeeSaved / 1e18);
        console2.log("Profit ratio: %d:1", maxFeeSaved / washCost);

        assertTrue(maxFeeSaved > washCost * 100, "Attack must be >100x profitable");
        console2.log("CONFIRMED: original 5% estimate matches on-chain maximum exactly");
    }
}

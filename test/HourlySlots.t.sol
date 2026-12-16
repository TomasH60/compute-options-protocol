// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {IERC1155Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ComputeOptionRegistry} from "../src/ComputeOptionRegistry.sol";
import {ComputeOption} from "../src/ComputeOption.sol";
import {IComputeOption} from "../src/interfaces/IComputeOption.sol";
import {Vault} from "../src/Vault.sol";
import {MockOrderBook} from "../script/MockOrderBook.sol";
import {MockUSDC} from "../script/MockUSDC.sol";
import "../src/Errors.sol" as Errors;

contract HourlySlotsTest is Test {
    ComputeOptionRegistry private registry;
    MockUSDC private usdc;
    ComputeOption private market;
    Vault private vault;
    MockOrderBook private book;
    address private constant PROVIDER = address(0xA11CE);
    string internal constant AKASH_PROVIDER = "akash1f667m5r37r6gchhc9jfr7enzl8fvswv7ae3jvj";
    string private constant AKASH_TENANT = "akash1wxr49evm8hddnx9ujsdtd86gk46s7ejnccqfmy";
    address private constant BUYER = address(0xB0B);

    function setUp() public {
        vm.warp(1_000);
        usdc = new MockUSDC();
        registry = new ComputeOptionRegistry(address(usdc));
        vault = registry.VAULT();
        book = new MockOrderBook(address(registry), address(usdc));
        registry.setOrderBook(address(book));
        uint64[] memory slots = new uint64[](24);
        for (uint64 i; i < 24; ++i) {
            slots[i] = 10_000 + i * 1 hours;
        }
        market = ComputeOption(registry.createOption(IComputeOption.Grade.A, 9_000, slots, ""));
    }

    function fund(uint256 amount) private {
        usdc.mint(PROVIDER, amount);
        vm.startPrank(PROVIDER);
        usdc.approve(address(vault), amount);
        vault.deposit(amount);
        vm.stopPrank();
    }

    function _fillSale(ComputeOption option, uint256 tokenId, uint256 units) private {
        option.setApprovalForAll(address(book), true);
        book.fillSale(option, BUYER, tokenId, units);
    }

    function testCreateWindowWithoutStrikesOrOffers() public view {
        assertEq(registry.optionCount(), 1);
        assertEq(market.slotCount(), 24);
        assertEq(market.seriesCount(), 0);
        assertEq(market.marketVersion(), 12);
    }

    function testMintLocksPremiumTimesQuantityFromProvider() public {
        fund(10_000_000);
        vm.prank(PROVIDER);
        (uint256 id, uint256 pos) = market.mintOptions(0, 1_000_000, 500_000, 5, AKASH_PROVIDER);
        assertEq(market.balanceOf(PROVIDER, id), 5);
        (address provider, uint256 locked) = vault.lockedPremiums(address(market), pos);
        assertEq(provider, PROVIDER);
        assertEq(locked, 2_500_000);
        assertEq(vault.availableBalance(PROVIDER), 7_500_000);
        assertEq(vault.totalLockedPremiums(), 2_500_000);
        assertEq(usdc.balanceOf(address(vault)), 10_000_000);
    }

    function testAkashProviderIsBoundToTheMintPosition() public {
        fund(2_000_000);
        vm.startPrank(PROVIDER);
        vm.expectRevert(Errors.InvalidAkashProviderAddress.selector);
        market.mintOptions(0, 1_000_000, 500_000, 1, "");
        vm.expectRevert(Errors.InvalidAkashProviderAddress.selector);
        market.mintOptions(0, 1_000_000, 500_000, 1, "akash1f667m5r37r6gchhc9jfr7enzl8fvswv7ae3jvq");
        assertEq(market.nextPositionId(), 0);
        assertEq(registry.VAULT().lockedBalance(PROVIDER), 0);
        (uint256 firstToken, uint256 first) = market.mintOptions(0, 1_000_000, 500_000, 1, AKASH_PROVIDER);
        (uint256 secondToken, uint256 second) = market.mintOptions(0, 1_000_000, 500_000, 1, AKASH_TENANT);
        vm.stopPrank();
        assertEq(firstToken, secondToken);
        (,,,,, string memory firstAddress) = market.mintPositions(first);
        (,,,,, string memory secondAddress) = market.mintPositions(second);
        assertEq(firstAddress, AKASH_PROVIDER);
        assertEq(secondAddress, AKASH_TENANT);
    }

    function testExerciseRecordsAkashProviderFromEachAssignedMintPosition() public {
        fund(1_000_000);
        vm.startPrank(PROVIDER);
        (uint256 tokenId, uint256 firstPosition) = market.mintOptions(0, 1_000_000, 500_000, 1, AKASH_PROVIDER);
        (uint256 secondTokenId, uint256 secondPosition) = market.mintOptions(0, 1_000_000, 500_000, 1, AKASH_TENANT);
        assertEq(tokenId, secondTokenId);
        _fillSale(market, tokenId, 2);
        vm.stopPrank();

        usdc.mint(BUYER, 2_000_000);
        vm.startPrank(BUYER);
        usdc.approve(address(market), 2_000_000);
        uint256 firstClaim = market.exercise(tokenId, AKASH_TENANT);
        uint256 secondClaim = market.exercise(tokenId, AKASH_TENANT);
        vm.stopPrank();

        (,,, uint256 firstAssignedPosition,,, string memory firstAddress,) = market.claims(firstClaim);
        (,,, uint256 secondAssignedPosition,,, string memory secondAddress,) = market.claims(secondClaim);
        assertEq(firstAssignedPosition, firstPosition);
        assertEq(secondAssignedPosition, secondPosition);
        assertEq(firstAddress, AKASH_PROVIDER);
        assertEq(secondAddress, AKASH_TENANT);
    }

    function testInsufficientCollateralRevertsEntireMint() public {
        fund(2_000_000);
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(Errors.InsufficientAvailable.selector, 2_000_000, 2_500_000));
        market.mintOptions(0, 1_000_000, 500_000, 5, AKASH_PROVIDER);
        assertEq(market.nextPositionId(), 0);
        assertEq(market.seriesCount(), 0);
        assertEq(vault.availableBalance(PROVIDER), 2_000_000);
        assertEq(vault.totalLockedPremiums(), 0);
    }

    function testBindingIsForTheExerciserAndOneClaimPerDeploymentGroup() public {
        fund(2_000_000);
        vm.startPrank(PROVIDER);
        (uint256 tokenId,) = market.mintOptions(0, 1_000_000, 500_000, 3, AKASH_PROVIDER);
        _fillSale(market, tokenId, 3);
        vm.stopPrank();
        usdc.mint(BUYER, 3_000_000);
        vm.startPrank(BUYER);
        usdc.approve(address(market), 3_000_000);
        uint256 first = market.exercise(tokenId, AKASH_TENANT);
        uint256 second = market.exercise(tokenId, AKASH_TENANT);
        uint256 third = market.exercise(tokenId, AKASH_TENANT);
        vm.stopPrank();

        bytes32 network = "sandbox-2";
        bytes32 hash = keccak256("manifest");
        vm.prank(PROVIDER);
        vm.expectRevert(Errors.Unauthorized.selector);
        market.bindDeployment(first, network, 123, 1, hash);
        vm.startPrank(BUYER);
        vm.expectRevert(Errors.InvalidDeploymentBinding.selector);
        market.bindDeployment(first, network, 123, 1, bytes32(0));
        vm.warp(9_000);
        market.bindDeployment(first, network, 123, 1, hash);
        assertEq(registry.claimForDeployment(network, AKASH_TENANT, 123, 1), first);
        (bytes32 boundNetwork, uint64 dseq, uint32 gseq, bytes32 boundHash) = market.deploymentBindings(first);
        assertEq(boundNetwork, network);
        assertEq(dseq, 123);
        assertEq(gseq, 1);
        assertEq(boundHash, hash);
        vm.expectRevert(Errors.DeploymentAlreadyBound.selector);
        market.bindDeployment(first, network, 124, 1, hash);
        vm.expectRevert(Errors.DeploymentAlreadyBound.selector);
        market.bindDeployment(second, network, 123, 1, hash);
        vm.warp(10_000);
        vm.expectRevert(Errors.DeploymentBindingTooLate.selector);
        market.bindDeployment(third, network, 124, 1, hash);
        vm.stopPrank();
    }

    function testWithdrawOnlyFreeBalanceAndExpiryDoesNotReleaseLocks() public {
        fund(10_000_000);
        vm.startPrank(PROVIDER);
        market.mintOptions(0, 1_000_000, 500_000, 5, AKASH_PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(Errors.InsufficientAvailable.selector, 7_500_000, 7_500_001));
        vault.withdraw(7_500_001);
        vault.withdraw(7_500_000);
        vm.warp(200_000);
        vm.expectRevert(abi.encodeWithSelector(Errors.InsufficientAvailable.selector, 0, 1));
        vault.withdraw(1);
        vm.stopPrank();
        assertEq(usdc.balanceOf(address(vault)), 2_500_000);
        assertEq(vault.totalLockedPremiums(), 2_500_000);
    }

    function testEachMintUsesItsOwnPremiumAndPreservesExistingStrike() public {
        fund(10_000_000);
        vm.startPrank(PROVIDER);
        (uint256 low, uint256 p1) = market.mintOptions(1, 1_000_000, 500_000, 5, AKASH_PROVIDER);
        (uint256 high, uint256 p2) = market.mintOptions(1, 2_000_000, 750_000, 2, AKASH_PROVIDER);
        {
            (uint256 reused, uint256 p3) = market.mintOptions(1, 1_000_000, 600_000, 1, AKASH_PROVIDER);
            assertEq(low, reused);
            (, uint256 l3) = vault.lockedPremiums(address(market), p3);
            assertEq(l3, 600_000);
        }
        _fillSale(market, low, 1);
        _fillSale(market, high, 1);
        vm.stopPrank();
        assertEq(market.seriesCount(), 2);
        assertEq(market.akashRateScaled(low), 1_666_666_666);
        assertEq(market.akashRateScaled(high), 3_333_333_333);
        {
            (, uint256 l1) = vault.lockedPremiums(address(market), p1);
            (, uint256 l2) = vault.lockedPremiums(address(market), p2);
            assertEq(l1, 2_500_000);
            assertEq(l2, 1_500_000);
        }
        usdc.mint(BUYER, 3_000_000);
        vm.startPrank(BUYER);
        usdc.approve(address(market), 3_000_000);
        uint256 claim = market.exercise(low, AKASH_TENANT);
        (,,, uint256 position, uint256 strike, string memory tenant,, uint256 rate) = market.claims(claim);
        assertEq(tenant, AKASH_TENANT);
        assertEq(position, p1);
        assertEq(strike, 1_000_000);
        assertEq(rate, market.akashRateScaled(low));
        claim = market.exercise(high, AKASH_TENANT);
        (,,, position, strike,,, rate) = market.claims(claim);
        assertEq(position, p2);
        assertEq(strike, 2_000_000);
        assertEq(rate, market.akashRateScaled(high));
        vm.stopPrank();
        assertEq(vault.totalLockedPremiums(), 4_600_000);
    }

    function testProviderAndTenantCanBurnOnlyTheirOwnHoldings() public {
        fund(2_000_000);
        vm.startPrank(PROVIDER);
        (uint256 id, uint256 positionId) = market.mintOptions(0, 1_000_000, 500_000, 4, AKASH_PROVIDER);
        _fillSale(market, id, 2);
        registry.burnOptions(address(market), id, 1);
        vm.stopPrank();
        assertEq(market.balanceOf(PROVIDER, id), 1);
        assertEq(market.balanceOf(BUYER, id), 2);

        vm.startPrank(BUYER);
        vm.expectRevert(Errors.Unauthorized.selector);
        market.burnFromRegistry(PROVIDER, id, 1);
        vm.expectRevert(abi.encodeWithSelector(IERC1155Errors.ERC1155InsufficientBalance.selector, BUYER, 2, 3, id));
        registry.burnOptions(address(market), id, 3);
        registry.burnOptions(address(market), id, 2);
        vm.stopPrank();

        assertEq(market.balanceOf(BUYER, id), 0);
        assertEq(market.balanceOf(PROVIDER, id), 1);
        assertEq(registry.claimCount(), 0);
        (, uint256 locked) = vault.lockedPremiums(address(market), positionId);
        assertEq(locked, 500_000);
        assertEq(vault.availableBalance(PROVIDER), 1_500_000);
        assertEq(vault.lockedBalance(PROVIDER), 500_000);
        assertEq(vault.totalLockedPremiums(), 500_000);

        usdc.mint(PROVIDER, 1_000_000);
        vm.startPrank(PROVIDER);
        vault.withdraw(1_500_000);
        usdc.approve(address(market), 1_000_000);
        vm.expectRevert(abi.encodeWithSelector(Errors.InsufficientExercisableOptions.selector, id, 0, 1));
        market.exercise(id, AKASH_TENANT);
        vm.stopPrank();
        assertEq(registry.claimCount(), 0);
    }

    function testProviderBurnUsesOwnPositionBeforeOtherProviders() public {
        fund(2_000_000);
        vm.prank(PROVIDER);
        (uint256 id, uint256 first) = market.mintOptions(0, 1_000_000, 500_000, 4, AKASH_PROVIDER);
        usdc.mint(BUYER, 2_000_000);
        vm.startPrank(BUYER);
        usdc.approve(address(vault), 2_000_000);
        vault.deposit(2_000_000);
        (, uint256 second) = market.mintOptions(0, 1_000_000, 1_000_000, 2, AKASH_PROVIDER);
        registry.burnOptions(address(market), id, 1);
        vm.stopPrank();

        assertEq(market.burnedUnits(first), 0);
        assertEq(market.burnedUnits(second), 1);
        assertEq(vault.lockedBalance(PROVIDER), 2_000_000);
        assertEq(vault.availableBalance(BUYER), 1_000_000);
    }

    function testDeliveryConfirmationReleasesOnlyTheAssignedUnitOnce() public {
        fund(5_000_000);
        vm.startPrank(PROVIDER);
        (uint256 id, uint256 positionId) = market.mintOptions(0, 1_000_000, 500_000, 10, AKASH_PROVIDER);
        _fillSale(market, id, 1);
        registry.burnOptions(address(market), id, 2);
        vault.withdraw(1_000_000);
        vm.stopPrank();

        usdc.mint(BUYER, 1_000_000);
        vm.startPrank(BUYER);
        usdc.approve(address(market), 1_000_000);
        uint256 claimId = market.exercise(id, AKASH_TENANT);
        vm.expectRevert(Errors.DeliverySlotNotEnded.selector);
        market.confirmDelivery(claimId);
        vm.stopPrank();
        assertEq(vault.availableBalance(PROVIDER), 0);
        assertEq(vault.lockedBalance(PROVIDER), 4_000_000);
        assertEq(usdc.balanceOf(address(market)), 1_000_000);

        vm.warp(13_600);
        vm.prank(PROVIDER);
        vm.expectRevert(Errors.Unauthorized.selector);
        market.confirmDelivery(claimId);

        vm.startPrank(BUYER);
        market.confirmDelivery(claimId);
        vm.expectRevert(abi.encodeWithSelector(Errors.DeliveryAlreadyConfirmed.selector, claimId));
        market.confirmDelivery(claimId);
        vm.stopPrank();

        assertTrue(market.deliveryConfirmed(claimId));
        (, uint256 locked) = vault.lockedPremiums(address(market), positionId);
        assertEq(locked, 3_500_000);
        assertEq(vault.lockedBalance(PROVIDER), 3_500_000);
        assertEq(vault.totalLockedPremiums(), 3_500_000);
        assertEq(usdc.balanceOf(address(market)), 0);
        assertEq(usdc.balanceOf(PROVIDER), 2_000_000);
        vm.prank(PROVIDER);
        vault.withdraw(500_000);
    }

    function testRejectsBurnsInUnregisteredMarkets() public {
        vm.expectRevert(Errors.OptionNotRegistered.selector);
        registry.burnOptions(address(usdc), 0, 1);
    }

    function testOnlyAuthorizedMarketCanLockAndInvalidMintTermsRevert() public {
        fund(10);
        vm.expectRevert(Errors.Unauthorized.selector);
        vault.lockPremium(PROVIDER, 1, 1);
        vm.startPrank(PROVIDER);
        vm.expectRevert(Errors.InvalidMintTerms.selector);
        market.mintOptions(0, 0, 1, 1, AKASH_PROVIDER);
        vm.expectRevert(Errors.InvalidMintTerms.selector);
        market.mintOptions(0, 1, 0, 1, AKASH_PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(Errors.InvalidSlotIndex.selector, 24));
        market.mintOptions(24, 1, 1, 1, AKASH_PROVIDER);
        vm.warp(9_000);
        vm.expectRevert(Errors.OptionExpired.selector);
        market.mintOptions(0, 1, 1, 1, AKASH_PROVIDER);
        vm.stopPrank();
    }

    function testExerciseAllocatesDistinctClaimIdsAcrossMarkets() public {
        uint64[] memory slots = new uint64[](1);
        slots[0] = 10_000;
        ComputeOption secondMarket = ComputeOption(registry.createOption(IComputeOption.Grade.B, 9_000, slots, ""));
        vm.expectRevert(Errors.OptionNotRegistered.selector);
        registry.allocateClaimId();
        assertEq(registry.claimMarket(1), address(0));

        fund(1_000_000);
        vm.startPrank(PROVIDER);
        (uint256 firstToken,) = market.mintOptions(0, 1_000_000, 500_000, 1, AKASH_PROVIDER);
        (uint256 secondToken,) = secondMarket.mintOptions(0, 1_000_000, 500_000, 1, AKASH_PROVIDER);
        _fillSale(market, firstToken, 1);
        _fillSale(secondMarket, secondToken, 1);
        vm.stopPrank();

        usdc.mint(BUYER, 2_000_000);
        vm.startPrank(BUYER);
        usdc.approve(address(market), 1_000_000);
        usdc.approve(address(secondMarket), 1_000_000);
        uint256 firstClaim = market.exercise(firstToken, AKASH_TENANT);
        uint256 secondClaim = secondMarket.exercise(secondToken, AKASH_TENANT);
        vm.stopPrank();
        assertEq(firstClaim, 1);
        assertEq(secondClaim, 2);
        assertEq(registry.claimMarket(firstClaim), address(market));
        assertEq(registry.claimMarket(secondClaim), address(secondMarket));
        assertEq(registry.claimCount(), 2);
        (address exerciser, address provider,,,,,,) = secondMarket.claims(secondClaim);
        assertEq(exerciser, BUYER);
        assertEq(provider, PROVIDER);
    }

    function testInvalidAkashAddressLeavesOptionAndEscrowUntouched() public {
        fund(500_000);
        vm.startPrank(PROVIDER);
        (uint256 id, uint256 positionId) = market.mintOptions(0, 1_000_000, 500_000, 1, AKASH_PROVIDER);
        _fillSale(market, id, 1);
        vm.stopPrank();
        usdc.mint(BUYER, 1_000_000);

        vm.startPrank(BUYER);
        usdc.approve(address(market), 1_000_000);
        vm.expectRevert(Errors.InvalidAkashTenantAddress.selector);
        market.exercise(id, "");
        vm.expectRevert(Errors.InvalidAkashTenantAddress.selector);
        market.exercise(id, "akash1wxr49evm8hddnx9ujsdtd86gk46s7ejnccqfmz");
        vm.stopPrank();

        assertEq(market.balanceOf(BUYER, id), 1);
        assertEq(registry.claimCount(), 0);
        assertEq(usdc.balanceOf(BUYER), 1_000_000);
        (,,,, uint256 assigned,) = market.mintPositions(positionId);
        assertEq(assigned, 0);
    }
}

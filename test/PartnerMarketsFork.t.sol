// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Against the live PFWAMarketFactory on Robinhood Chain: FORK_URL=<rpc> forge test --match-path test/PartnerMarketsFork.t.sol
import {Test} from "forge-std/Test.sol";
import {PartnerMarkets, IPFWAMarketFactory} from "../src/PartnerMarkets.sol";
import {PartnerMarketsFactory} from "../src/PartnerMarketsFactory.sol";

interface IOptionToken {
    function costToBuyWithFee(uint256 amount) external view returns (uint256);
    function buy(uint256 amount) external payable;
    function creator() external view returns (address);
    function feePercentage() external view returns (uint256);
}

interface IFactoryView {
    function getMarket(uint256)
        external
        view
        returns (string memory, uint8, uint256, bool, address creator, uint256 winningOptionIndex, uint256 optionCount);
}

/// Runs against the live PFWAMarketFactory on Robinhood Chain.
contract PartnerMarketsForkTest is Test {
    IPFWAMarketFactory constant LIVE = IPFWAMarketFactory(0x7B38e940Cd649bc0C701c42eE1A6ceff75584afa);
    address constant SAFE = 0x85eb79DBCc50eB3DA0Ee10460109991E863d2666;

    PartnerMarketsFactory deployer;
    PartnerMarkets pm;
    address partner = makeAddr("partner");
    address maker = makeAddr("maker");
    address buyer = makeAddr("buyer");
    address bot = makeAddr("bot");

    function setUp() public {
        string memory url = vm.envOr("FORK_URL", string(""));
        if (bytes(url).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(url);
        deployer = new PartnerMarketsFactory();
        address predicted = deployer.predict(LIVE, partner, 5_000, SAFE, bot);
        pm = deployer.create(LIVE, partner, 5_000, SAFE, bot);
        assertEq(address(pm), predicted, "predict");
        vm.deal(maker, 1 ether);
        vm.deal(buyer, 10 ether);
    }

    function _create() internal returns (uint256 id, address[] memory tokens) {
        string[] memory opts = new string[](2);
        opts[0] = "YES";
        opts[1] = "NO";
        uint256 fee = LIVE.marketCreationFee();
        vm.prank(maker);
        (id, tokens) = pm.createMarket{value: fee}("Will pumpfun launch over 40,000 tokens on Dec 5?", opts, block.timestamp + 3 days, 0);
    }

    function test_createdMarketBelongsToRouter() public {
        (uint256 id, address[] memory tokens) = _create();
        (,,,, address creator,,) = IFactoryView(address(LIVE)).getMarket(id);
        assertEq(creator, address(pm));
        assertEq(IOptionToken(tokens[0]).creator(), address(pm));
        assertEq(pm.makerOfMarket(id), maker);
        assertEq(pm.makerOfToken(tokens[1]), maker);
    }

    function test_creatorFeeIsSplit() public {
        (, address[] memory tokens) = _create();
        IOptionToken t = IOptionToken(tokens[0]);
        uint256 amount = 1_000e18;
        uint256 cost = t.costToBuyWithFee(amount);
        uint256 before = address(pm).balance;
        vm.prank(buyer);
        t.buy{value: cost}(amount);
        uint256 got = address(pm).balance - before;
        assertGt(got, 0, "creator fee arrived");
        assertEq(pm.partnerOwed(), got / 2, "half to partner");
        assertEq(pm.makerOwed(maker), got - got / 2, "rest to maker");

        uint256 p0 = partner.balance;
        pm.payPartner();
        assertEq(partner.balance - p0, got / 2);
        uint256 m0 = maker.balance;
        pm.claim(maker);
        assertEq(maker.balance - m0, got - got / 2);
        assertEq(address(pm).balance, 0);
    }

    function test_partnerMovesPayoutsAndUnpaidFeesFollow() public {
        (, address[] memory tokens) = _create();
        IOptionToken t = IOptionToken(tokens[1]);
        uint256 cost = t.costToBuyWithFee(500e18);
        vm.prank(buyer);
        t.buy{value: cost}(500e18);
        uint256 owed = pm.partnerOwed();
        assertGt(owed, 0);

        address next = makeAddr("partner-evm-wallet");
        vm.expectRevert(PartnerMarkets.NotPartner.selector);
        vm.prank(maker);
        pm.setPartner(next);
        vm.prank(partner);
        pm.setPartner(next);
        pm.payPartner();
        assertEq(next.balance, owed);
    }

    function test_onlyResolverResolves() public {
        (uint256 id,) = _create();
        vm.expectRevert(PartnerMarkets.NotResolver.selector);
        vm.prank(maker);
        pm.resolve(id, 0);
        vm.prank(bot);
        pm.resolve(id, 1);
        (,,, bool resolved,, uint256 winner,) = IFactoryView(address(LIVE)).getMarket(id);
        assertTrue(resolved);
        assertEq(winner, 1);
    }

    function test_resolverCantResolveOtherMarkets() public {
        vm.expectRevert(PartnerMarkets.NotMadeHere.selector);
        vm.prank(bot);
        pm.resolve(0, 0);
    }

    function test_strayEthRefused() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(pm).call{value: 1}("");
        assertFalse(ok);
    }

    function test_adminChangesResolver() public {
        address bot2 = makeAddr("bot2");
        vm.expectRevert(PartnerMarkets.NotAdmin.selector);
        pm.setResolver(bot2);
        vm.prank(SAFE);
        pm.setResolver(bot2);
        assertEq(pm.resolver(), bot2);
    }

    function test_badSettingsRefused() public {
        vm.expectRevert(PartnerMarkets.BadShare.selector);
        deployer.create(LIVE, partner, 10_001, SAFE, bot);
        vm.expectRevert(PartnerMarkets.ZeroAddress.selector);
        deployer.create(LIVE, address(0), 5_000, SAFE, bot);
    }

    function test_allToPartner() public {
        PartnerMarkets all = deployer.create(LIVE, partner, 10_000, SAFE, bot);
        string[] memory opts = new string[](2);
        opts[0] = "YES";
        opts[1] = "NO";
        vm.prank(maker);
        (, address[] memory tokens) = all.createMarket{value: LIVE.marketCreationFee()}("x", opts, block.timestamp + 1 days, 0);
        IOptionToken t = IOptionToken(tokens[0]);
        uint256 cost = t.costToBuyWithFee(100e18);
        vm.prank(buyer);
        t.buy{value: cost}(100e18);
        assertEq(all.partnerOwed(), address(all).balance);
        assertEq(all.makerOwed(maker), 0);
    }
}

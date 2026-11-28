// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;
import {Test} from "forge-std/Test.sol";
import {InstitutionalTestAsset} from "./InstitutionalTestAsset.sol";

contract InstitutionalTestAssetTest is Test {
    function test_wrongNetworkCannotDeploy() public {
        vm.chainId(1);
        vm.expectRevert(InstitutionalTestAsset.WrongNetwork.selector);
        new InstitutionalTestAsset(address(this));
    }
    function test_sepoliaMintCapAndExactTransfers() public {
        vm.chainId(11155111);
        InstitutionalTestAsset asset = new InstitutionalTestAsset(address(this));
        address alice = address(0xA11CE);
        asset.mint(alice, asset.CAP());
        vm.expectRevert(InstitutionalTestAsset.InvalidOperation.selector);
        asset.mint(alice, 1);
        vm.prank(alice);
        vm.expectRevert(InstitutionalTestAsset.InvalidOperation.selector);
        asset.mint(alice, 1);
        vm.prank(alice);
        asset.approve(address(this), 7);
        asset.transferFrom(alice, address(this), 7);
        assertEq(asset.balanceOf(alice), asset.CAP()-7);
        assertEq(asset.balanceOf(address(this)), 7);
        assertEq(asset.allowance(alice,address(this)),0);
        assertEq(asset.totalSupply(),asset.CAP());
        asset.transfer(address(this),7);
        assertEq(asset.balanceOf(address(this)),7);
    }
}

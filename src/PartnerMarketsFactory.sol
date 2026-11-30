// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {PartnerMarkets, IPFWAMarketFactory} from "./PartnerMarkets.sol";

/// @title PartnerMarketsFactory
/// @notice Anyone can deploy a PartnerMarkets for any partner. The address comes from all its settings (CREATE2), so
///         it can be computed before it exists, and the same settings can only be deployed once.
contract PartnerMarketsFactory {
    event PartnerMarketsCreated(
        address indexed partnerMarkets,
        address indexed factory,
        address indexed partner,
        uint16 partnerBps,
        address admin,
        address resolver
    );

    function create(IPFWAMarketFactory factory, address partner, uint16 partnerBps, address admin, address resolver)
        external
        returns (PartnerMarkets pm)
    {
        pm = new PartnerMarkets{salt: _salt(factory, partner, partnerBps, admin, resolver)}(
            factory, partner, partnerBps, admin, resolver
        );
        emit PartnerMarketsCreated(address(pm), address(factory), partner, partnerBps, admin, resolver);
    }

    /// @notice Where create() with these settings puts the contract (also before it exists).
    function predict(IPFWAMarketFactory factory, address partner, uint16 partnerBps, address admin, address resolver)
        external
        view
        returns (address)
    {
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                _salt(factory, partner, partnerBps, admin, resolver),
                keccak256(
                    abi.encodePacked(
                        type(PartnerMarkets).creationCode, abi.encode(factory, partner, partnerBps, admin, resolver)
                    )
                )
            )
        );
        return address(uint160(uint256(hash)));
    }

    function _salt(IPFWAMarketFactory factory, address partner, uint16 partnerBps, address admin, address resolver)
        private
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(factory, partner, partnerBps, admin, resolver));
    }
}

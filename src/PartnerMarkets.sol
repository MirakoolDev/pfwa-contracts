// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// The parts of PFWAMarketFactory (bonding curve markets) this contract uses.
interface IPFWAMarketFactory {
    function marketCreationFee() external view returns (uint256);
    function createMarket(string calldata name, string[] calldata optionNames, uint256 expirationTime, uint8 marketType)
        external
        payable
        returns (uint256 marketId, address[] memory optionTokens);
    function resolveMarket(uint256 marketId, uint256 winningOptionIndex) external;
}

/// @title PartnerMarkets
/// @notice Creates PFWA bonding curve markets for a partner, such as a data provider whose numbers the markets settle on.
///
/// PFWAMarketFactory makes whoever calls createMarket the market's creator, and every buy (and every sell after the
/// deadline) pays the creator a fee. Markets created through this contract have this contract as their creator, so
/// it collects those fees and splits them: `partnerBps` of each fee to the partner, the rest to the wallet that made
/// the market (the maker). The protocol's own fee is not touched.
///
/// Fees build up here and anyone can pay them out: payPartner() sends the partner's share to the partner's current
/// address, claim(maker) sends a maker theirs. The partner can move its payouts to a new address (setPartner), and
/// unpaid fees follow it.
///
/// Because this contract is the creator, makers can't resolve their own markets. The resolver (our resolution bot)
/// resolves them through resolve(), from the market's data source; after the factory's grace period the factory's
/// relayer and owner can also resolve them directly, as for any market. The admin can change the resolver and hand
/// the admin role on. Nobody can take fees: they only ever go to the partner and the makers.
contract PartnerMarkets {
    uint16 public constant BPS = 10_000;

    IPFWAMarketFactory public immutable factory;
    /// Share of each creator fee that goes to the partner, in basis points (10000 = all of it).
    uint16 public immutable partnerBps;

    address public partner;
    address public admin;
    address public resolver;

    /// The partner's unpaid fees.
    uint256 public partnerOwed;
    /// Each maker's unpaid fees.
    mapping(address maker => uint256) public makerOwed;
    /// Option token => the maker of its market. Creator fees arrive from the option tokens.
    mapping(address token => address) public makerOfToken;
    /// Factory market id => its maker (zero if it wasn't made here).
    mapping(uint256 marketId => address) public makerOfMarket;

    event PartnerMarketCreated(uint256 indexed marketId, address indexed maker, address[] optionTokens);
    event FeeReceived(address indexed token, address indexed maker, uint256 toPartner, uint256 toMaker);
    event PartnerPaid(address indexed partner, uint256 amount);
    event MakerPaid(address indexed maker, uint256 amount);
    event PartnerSet(address indexed partner);
    event AdminSet(address indexed admin);
    event ResolverSet(address indexed resolver);

    error ZeroAddress();
    error BadShare();
    error NotPartner();
    error NotAdmin();
    error NotResolver();
    error UnknownSender();
    error NotMadeHere();
    error TransferFailed();

    constructor(IPFWAMarketFactory factory_, address partner_, uint16 partnerBps_, address admin_, address resolver_) {
        if (address(factory_) == address(0) || partner_ == address(0) || admin_ == address(0) || resolver_ == address(0)) {
            revert ZeroAddress();
        }
        if (partnerBps_ > BPS) revert BadShare();
        factory = factory_;
        partnerBps = partnerBps_;
        partner = partner_;
        admin = admin_;
        resolver = resolver_;
        emit PartnerSet(partner_);
        emit AdminSet(admin_);
        emit ResolverSet(resolver_);
    }

    /// @notice Create a market whose creator fees are split between the partner and you. Send exactly the factory's
    ///         marketCreationFee() (the factory checks it).
    function createMarket(string calldata name, string[] calldata optionNames, uint256 expirationTime, uint8 marketType)
        external
        payable
        returns (uint256 marketId, address[] memory optionTokens)
    {
        (marketId, optionTokens) =
            factory.createMarket{value: msg.value}(name, optionNames, expirationTime, marketType);
        makerOfMarket[marketId] = msg.sender;
        for (uint256 i = 0; i < optionTokens.length; i++) {
            makerOfToken[optionTokens[i]] = msg.sender;
        }
        emit PartnerMarketCreated(marketId, msg.sender, optionTokens);
    }

    /// @notice Creator fees from the option tokens of markets made here. Anything else is refused.
    receive() external payable {
        address maker = makerOfToken[msg.sender];
        if (maker == address(0)) revert UnknownSender();
        uint256 toPartner = (msg.value * partnerBps) / BPS;
        uint256 toMaker = msg.value - toPartner;
        if (toPartner > 0) partnerOwed += toPartner;
        if (toMaker > 0) makerOwed[maker] += toMaker;
        emit FeeReceived(msg.sender, maker, toPartner, toMaker);
    }

    /// @notice Anyone can send the partner its fees.
    function payPartner() external returns (uint256 amount) {
        amount = partnerOwed;
        partnerOwed = 0;
        _send(partner, amount);
        emit PartnerPaid(partner, amount);
    }

    /// @notice Anyone can send a maker their fees.
    function claim(address maker) external returns (uint256 amount) {
        amount = makerOwed[maker];
        makerOwed[maker] = 0;
        _send(maker, amount);
        emit MakerPaid(maker, amount);
    }

    /// @notice The resolver settles a market made here, from its data source.
    function resolve(uint256 marketId, uint256 winningOptionIndex) external {
        if (msg.sender != resolver) revert NotResolver();
        if (makerOfMarket[marketId] == address(0)) revert NotMadeHere();
        factory.resolveMarket(marketId, winningOptionIndex);
    }

    /// @notice The partner moves its payouts to a new address. Unpaid fees go there too.
    function setPartner(address next) external {
        if (msg.sender != partner) revert NotPartner();
        if (next == address(0)) revert ZeroAddress();
        partner = next;
        emit PartnerSet(next);
    }

    function setResolver(address next) external {
        if (msg.sender != admin) revert NotAdmin();
        if (next == address(0)) revert ZeroAddress();
        resolver = next;
        emit ResolverSet(next);
    }

    function setAdmin(address next) external {
        if (msg.sender != admin) revert NotAdmin();
        if (next == address(0)) revert ZeroAddress();
        admin = next;
        emit AdminSet(next);
    }

    function _send(address to, uint256 amount) private {
        if (amount == 0) return;
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }
}

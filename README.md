## Foundry

**Foundry is a blazing fast, portable and modular toolkit for Ethereum application development written in Rust.**

Foundry consists of:

- **Forge**: Ethereum testing framework (like Truffle, Hardhat and DappTools).
- **Cast**: Swiss army knife for interacting with EVM smart contracts, sending transactions and getting chain data.
- **Anvil**: Local Ethereum node, akin to Ganache, Hardhat Network.
- **Chisel**: Fast, utilitarian, and verbose solidity REPL.

## Documentation

https://book.getfoundry.sh/

## Usage

The [protocol design](PROTOCOL_DESIGN.md) describes the intended option book, provider pool, premium custody, and exercise flows alongside the current implementation boundary.

### Build

```shell
$ forge build
```

### Test

```shell
$ forge test
```

Run the provider/buyer examples locally with mock USDC. These commands simulate
transactions without broadcasting them:

```shell
$ make scenario-exercise
$ make scenario-expire
```

Run both with `make scenarios`. The equivalent direct Forge command is:

```shell
$ forge script script/ComputeOptionScenario.s.sol:ExerciseOptionScript --offline -vv
```

Replace `ExerciseOptionScript` with `ExpireOptionScript` for the other path.

### Format

```shell
$ forge fmt
```

### Lint and formatting checks

CI runs these checks on pushes and pull requests:

```shell
$ forge lint --deny notes
$ forge fmt --check
```

Lint warnings and notes fail CI. Run `forge fmt` to fix formatting locally.

### Gas Snapshots

```shell
$ forge snapshot
```

### Anvil

```shell
$ anvil
```

### Deploy

Deploy mock USDC, `ComputeOptionRegistry`, and its shared vault to an already
running default Anvil node:

```shell
$ make deploy
```

This uses `http://127.0.0.1:8545` and Anvil's first default unlocked account.
The script prints the addresses of all three contracts. The mock USDC has a
public `mint(address,uint256)` function for local testing. The registry deploys
the vault during construction, so there is no separate vault transaction.
It broadcasts the deployments without starting Anvil. Use an existing USDC
contract by setting `USDC_ADDRESS`:

```shell
$ make deploy RPC_URL=http://127.0.0.1:9545 DEPLOYER=0xYourUnlockedAccount USDC_ADDRESS=0xYourChainsUsdcAddress
```

`USDC_ADDRESS` is required on chains other than default Anvil chain ID 31337.

For commands to create a market, mint, transfer, exercise, and inspect balances
on Anvil, see [ANVIL_INTERACTIONS.md](ANVIL_INTERACTIONS.md).

The registry is deployed with a chain-specific USDC address. Version 10 uses
`createOption(grade, expiry, slotStarts, metadataURI)`: creation defines the GPU
configuration (currently RTX 5090 desktop, 32 GB VRAM), grade, shared exercise
deadline, and hourly delivery schedule. It does not set strikes or premiums.
The nonempty schedule must be increasing, nonoverlapping, and after expiry.
Exact grade/expiry/schedule terms identify one market, irrespective of later pricing.

Providers call `mintOptions(slotIndex, strike, premium, units, akashProviderAddress)`.
Each mint position stores its public Akash provider address. Exercise claims
store the assigned position ID and copy its Akash provider address. Minting locks
`premium * units` from the provider's deposited vault balance. There is no separate
bond input. A 0.50 USDC premium and five units require 2.50 USDC collateral.
Insufficient available balance reverts the mint atomically. The frontend displays
required collateral, available balance, and the missing amount before minting.

Providers use `Vault.deposit` and `withdraw` for available balances. Each
retired unit moves its mint-time premium from locked to available collateral.
Buyer payments go through the order book to the seller; they do not fund mint
collateral. Changing ask prices, transfers and resales leave existing locks unchanged.

A distinct `(hour, strike)` gets an internal ERC-1155 ID within the same market.
The mint returns `(tokenId, positionId)`; `offerFor(slotIndex, strike)` looks up
an existing ID. Repeating an hour/strike reuses that ID, even at a different
premium. A new strike creates another ID without changing old balances, orders,
provider positions, or exercise terms. `seriesCount()` reports the number of
minted hour/strike offers for order book compatibility; it is not the slot count.
`slotStartAt(index)` reads a scheduled hour before minting, while `slotStart(id)`,
`slotEnd(id)`, `slotIndexOf(id)`, `strikePrice(id)`, and `akashRateScaled(id)`
inspect minted offers.

The first mint stores the Akash rate for the offer. Pricing uses 1 USDC per ACT
and a reference block time of six seconds, or 600 blocks per hourly slot.
`akashRateScaled` is the rate in uact per block multiplied by 1,000,000 and
rounded down. A strike of 1 USDC produces a stored value of `1666666666`, which
represents `1666.666666 uact/block`. The reference block count is a pricing
assumption. Akash charges based on the blocks the lease actually runs.

A version-6 order book accepts markets with no minted offers. Newly minted offers
are announced by their market through `registerOffer`, which assigns a default
tick of one USDC base unit and minimum quantity 1. Providers can immediately list
new strikes without owning the book. Markets registered after minting can have
existing offers configured by the book owner using `setTokenIdInfos`.

Before the shared deadline, call `exercise(tokenId, akashTenantAddress)` on
the market. A completed primary order book fill adds the sold quantity to the
delivery queue for that hour and strike. A resale or direct transfer carries
the existing exercise balance. Unsold inventory stays in the provider wallet
or order book escrow and can be burned by the provider after withdrawal from
escrow. A seller with purchased and unsold units lists purchased units first.
Exercise burns one purchased unit and assigns the oldest available sold unit
in the queue. The strike is a reference price for Akash lease billing.
Exercise requires no USDC approval or transfer. `claims(claimId)`
returns the exerciser's Akash address, the assigned mint position's Akash
provider address, the reference strike, and the offer's stored `akashRateScaled`. Claim IDs are unique
across markets in one registry.
`claimMarket(claimId)` returns the market that stores the claim.
On markets with version 12, the exerciser can call
`bindDeployment(claimId, network, dseq, gseq, manifestHash)` once before the
slot starts. Encode the Akash network ID as a null-padded UTF-8 bytes32 and
use Akash's canonical manifest hash. The claim getter keeps its existing
layout. Read the stored deployment through `deploymentBindings(claimId)`.
`claimForDeployment(network, tenant, dseq, gseq)` on the registry provides the
reverse lookup and ensures one group can only be bound to one claim.
The assigned unit's collateral remains locked until the exerciser calls
`confirmDelivery(claimId)` on the market after the delivery slot ends. This
credits the provider's available vault balance once per claim. Akash handles
compute payments throughout the lease.

A holder can call `burnOptions(market, tokenId, quantity)` on the registry to
retire held options without exercising. Each burn releases the collateral
backing that quantity. Burns use the holder's own unsold units first, then
consume purchased units and their backing from the sold-unit queue. Collateral
for already exercised units is held separately through their claims.

Expiry alone does not release collateral. Delivery confirmation is the
exerciser's acknowledgment. The contracts do not verify GPU availability or
resolve failed or disputed deliveries.

**Redeploy the registry and order book after this API change.** The app uses
registry and market version 10 with order book version 6. The book deployment
script accepts the new registry.

### Cast

```shell
$ cast <subcommand>
```

### Help

```shell
$ forge --help
$ anvil --help
$ cast --help
```

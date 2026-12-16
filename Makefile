RPC_URL ?= http://192.168.100.28:8545
# First unlocked account on a default Anvil node.
DEPLOYER ?= 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
USDC_ADDRESS ?=

.PHONY: deploy scenario-exercise scenario-expire scenarios
deploy:
	@curl -fsS --connect-timeout 2 --max-time 5 -H 'Content-Type: application/json' \
		-d '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}' \
		"$(RPC_URL)" >/dev/null || { echo "Cannot reach Anvil at $(RPC_URL). Start it with: anvil"; exit 1; }
	USDC_ADDRESS="$(USDC_ADDRESS)" forge script script/ComputeOptionRegistry.s.sol:ComputeOptionRegistryScript \
		--rpc-url "$(RPC_URL)" \
		--sender "$(DEPLOYER)" \
		--unlocked \
		--broadcast

scenario-exercise:
	forge script script/ComputeOptionScenario.s.sol:ExerciseOptionScript --offline -vv

scenario-expire:
	forge script script/ComputeOptionScenario.s.sol:ExpireOptionScript --offline -vv

scenarios:
	@printf '\n############ 1 / 2: BUYER EXERCISES ############\n\n'
	@$(MAKE) --no-print-directory scenario-exercise
	@printf '\n############ 2 / 2: BUYER DOES NOT EXERCISE ############\n\n'
	@$(MAKE) --no-print-directory scenario-expire

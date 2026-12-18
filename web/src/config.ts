export const BSC_TESTNET = {
  chainId: 97,
  chainIdHex: '0x61',
  name: 'BNB Smart Chain Testnet',
  rpcUrl: 'https://data-seed-prebsc-1-s1.bnbchain.org:8545',
  explorer: 'https://testnet.bscscan.com',
  relayerUrl: 'https://relayer.testnet.zama.org',
  contracts: {
    veilClear: '0xd782C2Da3c6153Ba4c55Fa001ef191C823dEDf82', // Live BSC Testnet (chainId 97)
    cUSDCMock: '0xbD875FBC6048461f703691793049Da082CeF9e78',
    USDCMock: '0xf468c93b4f9c5fc72698d0674b7c5c61ced124dc',
    registry: '0x84c5B9669b1BA109D31096c64AFEF1473Ac4Db43',
    acl: '0x9Adac873Ae2f737AF011f0778305Cff0B220ac36',
    fhevmExecutor: '0x24f6bBCd97E2FE90E43cb9C32B89A9828d8Ece08',
    kmsVerifier: '0x1F7CAD0c05fDED5F988683AdfDB4F242b310cdcB',
  },
} as const;

export const USDC_MOCK_ABI = [
  'function balanceOf(address) view returns (uint256)',
  'function decimals() view returns (uint8)',
  'function mint(address to, uint256 amount) external',
  'function approve(address spender, uint256 amount) external returns (bool)',
];

export const CUSDC_MOCK_ABI = [
  'function wrap(address to, uint256 amount) external',
  'function setOperator(address operator, uint48 until) external',
  'function isOperator(address holder, address spender) view returns (bool)',
  'function confidentialBalanceOf(address account) view returns (bytes32)',
];

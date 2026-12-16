import React, { useState } from 'react';
import { BrowserProvider, Contract, parseUnits, formatUnits } from 'ethers';
import { BSC_TESTNET, USDC_MOCK_ABI, CUSDC_MOCK_ABI } from './config';
import {
  ClearingMode,
  ViewerRole,
  createInitialAuction,
  simPlaceBid,
  simFinalize,
  simClaimAllRefunds,
  simResolveKms,
} from './simulator';
import { FheCircuitSvg } from './components/FheCircuitSvg';

const BALANCES: Record<'Alice' | 'Bob' | 'Carol' | 'Attacker', number> = {
  Alice: 1000,
  Bob: 1000,
  Carol: 1000,
  Attacker: 0,
};

const ROLES: ViewerRole[] = ['Public', 'Seller', 'Alice', 'Bob', 'Carol', 'Auditor', 'Attacker'];

export const App: React.FC = () => {
  const [tab, setTab] = useState<'sandbox' | 'testnet'>('sandbox');
  const [auction, setAuction] = useState(createInitialAuction);
  const [role, setRole] = useState<ViewerRole>('Public');
  const [bidder, setBidder] = useState<'Alice' | 'Bob' | 'Carol' | 'Attacker'>('Alice');
  const [bidAmt, setBidAmt] = useState<string>('350');

  // Live BSC Testnet wallet state
  const [walletAddr, setWalletAddr] = useState<string>('');
  const [chainId, setChainId] = useState<number | null>(null);
  const [usdcBal, setUsdcBal] = useState<string>('—');
  const [cUsdcHandle, setCUsdcHandle] = useState<string>('—');
  const [opApproved, setOpApproved] = useState<boolean>(false);
  const [veilAddress, setVeilAddress] = useState<string>(BSC_TESTNET.contracts.veilClear);
  const [txStatus, setTxStatus] = useState<string>('Connect a browser wallet on BSC Testnet (Chain ID 97) to interact with live Zama cUSDCMock contracts.');

  const resetWithMode = (mode: ClearingMode) => {
    const base = createInitialAuction();
    setAuction({ ...base, mode });
  };

  const runDemoScenario = () => {
    let a = createInitialAuction();
    a = simPlaceBid(a, 'Alice', 120, BALANCES.Alice); // below reserve (200)
    a = simPlaceBid(a, 'Attacker', 999999, BALANCES.Attacker); // phantom 0-balance bid!
    a = simPlaceBid(a, 'Bob', 520, BALANCES.Bob);
    a = simPlaceBid(a, 'Carol', 360, BALANCES.Carol);
    setAuction(a);
  };

  const connectWallet = async () => {
    const eth = (window as unknown as { ethereum?: { request: (args: { method: string; params?: unknown[] }) => Promise<unknown> } }).ethereum;
    if (!eth) {
      setTxStatus('No injected EVM wallet detected (MetaMask / Rabby). Use the Interactive FHEVM Sandbox tab to test all flows immediately.');
      return;
    }
    try {
      setTxStatus('Requesting wallet connection...');
      await eth.request({ method: 'eth_requestAccounts' });
      try {
        await eth.request({ method: 'wallet_switchEthereumChain', params: [{ chainId: BSC_TESTNET.chainIdHex }] });
      } catch {
        await eth.request({
          method: 'wallet_addEthereumChain',
          params: [{
            chainId: BSC_TESTNET.chainIdHex,
            chainName: BSC_TESTNET.name,
            rpcUrls: [BSC_TESTNET.rpcUrl],
            nativeCurrency: { name: 'tBNB', symbol: 'tBNB', decimals: 18 },
            blockExplorerUrls: [BSC_TESTNET.explorer],
          }],
        });
      }
      const provider = new BrowserProvider(eth);
      const signer = await provider.getSigner();
      const addr = await signer.getAddress();
      const net = await provider.getNetwork();
      setWalletAddr(addr);
      setChainId(Number(net.chainId));
      await refreshBalances(provider, addr, veilAddress);
      setTxStatus(`Connected ${addr.slice(0, 6)}...${addr.slice(-4)} on Chain ID ${Number(net.chainId)}.`);
    } catch (e) {
      setTxStatus(`Wallet error: ${(e as Error).message}`);
    }
  };

  const refreshBalances = async (provider: BrowserProvider, addr: string, operatorAddr: string) => {
    const usdc = new Contract(BSC_TESTNET.contracts.USDCMock, USDC_MOCK_ABI, provider);
    const cusdc = new Contract(BSC_TESTNET.contracts.cUSDCMock, CUSDC_MOCK_ABI, provider);
    const [bal, handle, isOp] = await Promise.all([
      usdc.balanceOf(addr) as Promise<bigint>,
      cusdc.confidentialBalanceOf(addr) as Promise<string>,
      operatorAddr !== '0x0000000000000000000000000000000000000000'
        ? (cusdc.isOperator(addr, operatorAddr) as Promise<boolean>)
        : Promise.resolve(false),
    ]);
    setUsdcBal(formatUnits(bal, 6));
    setCUsdcHandle(handle);
    setOpApproved(isOp);
  };

  const mintAndWrap = async () => {
    const eth = (window as unknown as { ethereum?: { request: (args: { method: string; params?: unknown[] }) => Promise<unknown> } }).ethereum;
    if (!eth || !walletAddr) return;
    try {
      const provider = new BrowserProvider(eth);
      const signer = await provider.getSigner();
      const usdc = new Contract(BSC_TESTNET.contracts.USDCMock, USDC_MOCK_ABI, signer);
      const cusdc = new Contract(BSC_TESTNET.contracts.cUSDCMock, CUSDC_MOCK_ABI, signer);
      const amt = parseUnits('1000', 6);

      setTxStatus('1/3 Minting 1,000 USDCMock on BSC Testnet...');
      await (await usdc.mint(walletAddr, amt)).wait();
      setTxStatus('2/3 Approving cUSDCMock wrapper...');
      await (await usdc.approve(BSC_TESTNET.contracts.cUSDCMock, amt)).wait();
      setTxStatus('3/3 Wrapping 1,000 USDCMock -> encrypted cUSDCMock (ERC-7984)...');
      await (await cusdc.wrap(walletAddr, amt)).wait();

      await refreshBalances(provider, walletAddr, veilAddress);
      setTxStatus('Success! 1,000 USDCMock wrapped into encrypted cUSDCMock on BSC Testnet.');
    } catch (e) {
      setTxStatus(`Tx failed: ${(e as Error).message}`);
    }
  };

  const approveOperator = async () => {
    const eth = (window as unknown as { ethereum?: { request: (args: { method: string; params?: unknown[] }) => Promise<unknown> } }).ethereum;
    if (!eth || !walletAddr) return;
    try {
      const provider = new BrowserProvider(eth);
      const signer = await provider.getSigner();
      const cusdc = new Contract(BSC_TESTNET.contracts.cUSDCMock, CUSDC_MOCK_ABI, signer);
      const until = Math.floor(Date.now() / 1000) + 7 * 86400;
      setTxStatus('Authorizing VeilClear as ERC-7984 operator for 7 days...');
      await (await cusdc.setOperator(veilAddress, until)).wait();
      await refreshBalances(provider, walletAddr, veilAddress);
      setTxStatus('ERC-7984 operator approved.');
    } catch (e) {
      setTxStatus(`Operator tx failed: ${(e as Error).message}`);
    }
  };

  const canSeeReserve = role === 'Seller' || (role === 'Auditor' && auction.auditorEnabled);
  const canSeeClearing = role === 'Seller' || (role === 'Auditor' && auction.auditorEnabled);

  return (
    <div className="app-shell">
      <header className="topbar">
        <div>
          <div className="badge-row">
            <span className="pill gold">BNB CHAIN PRIVACY HACKATHON</span>
            <span className="pill blue">ZAMA FHEVM v0.14</span>
            <span className="pill green">ERC-7984 cUSDCMock</span>
          </div>
          <h1>VeilClear</h1>
          <p className="subtitle">
            Confidential Sealed-Bid Vickrey &amp; OTC Settlement Engine — Zero-Reveal Bids, Phantom-Bid Proof, Branchless Private Refunds.
          </p>
        </div>
        <div className="tab-switch">
          <button className={tab === 'sandbox' ? 'active' : ''} onClick={() => setTab('sandbox')}>
            Interactive FHE Sandbox
          </button>
          <button className={tab === 'testnet' ? 'active' : ''} onClick={() => setTab('testnet')}>
            Live BSC Testnet (97)
          </button>
        </div>
      </header>

      {tab === 'sandbox' ? (
        <main className="grid-layout">
          <section className="card full">
            <div className="card-head">
              <h2>Homomorphic Clearing Pipeline &amp; ACL Visibility Lens</h2>
              <div className="role-bar">
                <span className="label">View As:</span>
                {ROLES.map((r) => (
                  <button key={r} className={`role-btn ${role === r ? 'selected' : ''}`} onClick={() => setRole(r)}>
                    {r}
                  </button>
                ))}
              </div>
            </div>
            <FheCircuitSvg auction={auction} role={role} />
          </section>

          <section className="card">
            <div className="card-head">
              <h3>1. Auction Controls</h3>
              <div className="btn-row">
                <button className={auction.mode === 'Vickrey' ? 'mini active' : 'mini'} onClick={() => resetWithMode('Vickrey')}>
                  Vickrey (2nd-Price)
                </button>
                <button className={auction.mode === 'FirstPrice' ? 'mini active' : 'mini'} onClick={() => resetWithMode('FirstPrice')}>
                  First-Price
                </button>
              </div>
            </div>

            <div className="kv-list">
              <div><span>Lot Escrowed</span><strong>{auction.saleAmount}</strong></div>
              <div><span>Phase</span><strong className={`phase ${auction.phase.toLowerCase()}`}>{auction.phase}</strong></div>
              <div>
                <span>Encrypted Reserve</span>
                <strong className="mono">
                  {canSeeReserve ? `${auction.reservePrice} cUSDC (Decrypted)` : auction.reserveHandle}
                </strong>
              </div>
              <div>
                <span>Clearing Price</span>
                <strong className="mono">
                  {auction.phase === 'Open'
                    ? 'Encrypted (Bidding Open)'
                    : canSeeClearing
                      ? `${auction.clearingPrice} cUSDC (ACL Authorized)`
                      : `${auction.clearingHandle} [ACL DENIED]`}
                </strong>
              </div>
            </div>

            <div className="action-box">
              <h4>Submit Sealed Bid (Simulated Zama ZKPoK)</h4>
              <div className="form-row">
                <select value={bidder} onChange={(e) => setBidder(e.target.value as typeof bidder)}>
                  <option value="Alice">Alice (Bal: 1,000 cUSDC)</option>
                  <option value="Bob">Bob (Bal: 1,000 cUSDC)</option>
                  <option value="Carol">Carol (Bal: 1,000 cUSDC)</option>
                  <option value="Attacker">Attacker (Bal: 0 cUSDC — Phantom Attack!)</option>
                </select>
                <input
                  type="number"
                  min={1}
                  value={bidAmt}
                  onChange={(e) => setBidAmt(e.target.value)}
                  placeholder="cUSDC bid"
                />
                <button
                  className="primary"
                  disabled={auction.phase !== 'Open'}
                  onClick={() => setAuction((a) => simPlaceBid(a, bidder, Math.max(1, Number(bidAmt) || 0), BALANCES[bidder]))}
                >
                  Encrypt &amp; Bid
                </button>
              </div>
              <div className="btn-row wrap">
                <button className="secondary" onClick={runDemoScenario}>
                  Load 4-Bidder Demo (incl. Phantom Attack)
                </button>
                <button className="warn" disabled={auction.phase !== 'Open'} onClick={() => setAuction(simFinalize)}>
                  Finalize Auction
                </button>
                <button className="ok" disabled={auction.phase === 'Open'} onClick={() => setAuction(simClaimAllRefunds)}>
                  Claim Branchless Refunds
                </button>
                <button className="blue-btn" disabled={auction.phase !== 'Finalized'} onClick={() => setAuction(simResolveKms)}>
                  KMS Deliver Lot
                </button>
              </div>
            </div>
          </section>

          <section className="card">
            <div className="card-head">
              <h3>2. Encrypted Ledger &amp; ACL Matrix ({role} View)</h3>
              <span className="pill dark">{auction.bids.length} Sealed Bids</span>
            </div>
            {auction.bids.length === 0 ? (
              <p className="muted">No bids yet. Click &ldquo;Load 4-Bidder Demo&rdquo; to watch Vickrey clearing + ERC-7984 phantom-bid defense in action.</p>
            ) : (
              <table className="ledger-table">
                <thead>
                  <tr>
                    <th>Bidder</th>
                    <th>Deposited Bid</th>
                    <th>Paid Price</th>
                    <th>Refund</th>
                  </tr>
                </thead>
                <tbody>
                  {auction.bids.map((b) => {
                    const isSelf = role === b.bidder;
                    return (
                      <tr key={b.bidder}>
                        <td>
                          <strong>{b.bidder}</strong>
                          {b.bidder === 'Attacker' && <span className="tag red">0 BAL</span>}
                        </td>
                        <td className="mono">
                          {isSelf ? `${b.actualDeposited} cUSDC` : b.handle.slice(0, 14) + '...'}
                        </td>
                        <td className="mono">
                          {!b.refundClaimed
                            ? '—'
                            : isSelf
                              ? `${b.paidPrice} cUSDC`
                              : 'ACL DENIED'}
                        </td>
                        <td className="mono">
                          {!b.refundClaimed
                            ? 'Unclaimed'
                            : isSelf
                              ? `${b.refundAmount} cUSDC`
                              : 'ACL DENIED'}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            )}

            <div className="trace-box">
              <h4>Execution Trace (Exact `VeilClear.sol` Semantics)</h4>
              <ul>
                {auction.trace.map((line, i) => (
                  <li key={i} className="mono">{line}</li>
                ))}
              </ul>
            </div>
          </section>
        </main>
      ) : (
        <main className="grid-layout">
          <section className="card full">
            <div className="card-head">
              <h2>BNB Smart Chain Testnet Live Console (Chain ID 97)</h2>
              <button className="primary" onClick={connectWallet}>
                {walletAddr ? `${walletAddr.slice(0, 6)}...${walletAddr.slice(-4)} (Chain ${chainId})` : 'Connect MetaMask / Rabby'}
              </button>
            </div>
            <p className="status-bar mono">{txStatus}</p>

            <div className="kv-list two-col">
              <div><span>Zama Relayer</span><strong className="mono">{BSC_TESTNET.relayerUrl}</strong></div>
              <div><span>Official cUSDCMock (ERC-7984)</span><strong className="mono">{BSC_TESTNET.contracts.cUSDCMock}</strong></div>
              <div><span>Official USDCMock (ERC-20)</span><strong className="mono">{BSC_TESTNET.contracts.USDCMock}</strong></div>
              <div><span>Zama ACL Contract</span><strong className="mono">{BSC_TESTNET.contracts.acl}</strong></div>
              <div><span>Your USDCMock Balance</span><strong className="mono">{usdcBal} USDC</strong></div>
              <div><span>Your cUSDCMock Handle</span><strong className="mono">{cUsdcHandle.slice(0, 22)}{cUsdcHandle.length > 22 ? '...' : ''}</strong></div>
            </div>

            <div className="action-box">
              <h4>1-Click BSC Testnet Confidential Funding &amp; Operator Setup</h4>
              <div className="form-row">
                <input
                  value={veilAddress}
                  onChange={(e) => setVeilAddress(e.target.value)}
                  placeholder="Deployed VeilClear address on BSC Testnet (0x...)"
                />
                <button className="primary" disabled={!walletAddr} onClick={mintAndWrap}>
                  Mint &amp; Wrap 1,000 cUSDCMock
                </button>
                <button className="secondary" disabled={!walletAddr || veilAddress === '0x0000000000000000000000000000000000000000'} onClick={approveOperator}>
                  {opApproved ? 'Operator Approved ✓' : 'Approve VeilClear Operator'}
                </button>
              </div>
            </div>
          </section>
        </main>
      )}
    </div>
  );
};

import React from 'react';
import { SimAuction, ViewerRole } from '../simulator';

interface Props {
  auction: SimAuction;
  role: ViewerRole;
}

export const FheCircuitSvg: React.FC<Props> = ({ auction, role }) => {
  const activeStep = auction.phase === 'Open' ? (auction.bids.length > 0 ? 1 : 0) : auction.phase === 'Finalized' ? 2 : 3;
  const canSeeClearing = role === 'Seller' || (role === 'Auditor' && auction.auditorEnabled);
  const winningBid = auction.bids.find((b) => b.bidder === auction.winner);
  const isRoleWinner = winningBid && role === winningBid.bidder && winningBid.refundClaimed;

  const clearingLabel =
    auction.phase === 'Open'
      ? 'CIPHERTEXT (PENDING)'
      : canSeeClearing || isRoleWinner
        ? `${auction.clearingPrice} cUSDC (ACL OK)`
        : auction.clearingHandle.slice(0, 14) + '...';

  const winnerLabel =
    auction.phase === 'Settled'
      ? auction.winner ?? '0x0000 (Reserve Unmet)'
      : auction.phase === 'Finalized'
        ? 'KMS DECRYPT READY'
        : auction.winnerHandle.slice(0, 14) + '...';

  return (
    <svg viewBox="0 0 920 210" className="circuit-svg" role="img" aria-label="VeilClear FHE Homomorphic Pipeline">
      <defs>
        <linearGradient id="accentGrad" x1="0" y1="0" x2="1" y2="0">
          <stop offset="0%" stopColor="#f0b90b" />
          <stop offset="100%" stopColor="#38bdf8" />
        </linearGradient>
        <marker id="arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
          <path d="M 0 1 L 10 5 L 0 9 z" fill="#64748b" />
        </marker>
        <marker id="arrowActive" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
          <path d="M 0 1 L 10 5 L 0 9 z" fill="#f0b90b" />
        </marker>
      </defs>

      {/* Background grid */}
      <rect x="0" y="0" width="920" height="210" rx="14" fill="#0b1120" stroke="#1e293b" strokeWidth="1.5" />

      {/* Connecting arrows */}
      <line x1="210" y1="95" x2="248" y2="95" stroke={activeStep >= 1 ? '#f0b90b' : '#475569'} strokeWidth="2" markerEnd={activeStep >= 1 ? 'url(#arrowActive)' : 'url(#arrow)'} />
      <line x1="468" y1="95" x2="506" y2="95" stroke={activeStep >= 2 ? '#f0b90b' : '#475569'} strokeWidth="2" markerEnd={activeStep >= 2 ? 'url(#arrowActive)' : 'url(#arrow)'} />
      <line x1="706" y1="95" x2="740" y2="95" stroke={activeStep >= 3 ? '#38bdf8' : '#475569'} strokeWidth="2" markerEnd={activeStep >= 3 ? 'url(#arrowActive)' : 'url(#arrow)'} />

      {/* Stage 1: ERC-7984 Pull */}
      <g transform="translate(18, 28)">
        <rect width="192" height="134" rx="10" fill="#111827" stroke={activeStep >= 1 ? '#f0b90b' : '#334155'} strokeWidth="1.6" />
        <text x="14" y="24" fill="#f0b90b" fontSize="11" fontWeight="700" fontFamily="monospace">1. ERC-7984 COLLATERAL</text>
        <text x="14" y="48" fill="#e2e8f0" fontSize="12" fontWeight="600">cUSDCMock Pull</text>
        <text x="14" y="70" fill="#94a3b8" fontSize="10.5" fontFamily="monospace">actualBid =</text>
        <text x="14" y="86" fill="#38bdf8" fontSize="10.5" fontFamily="monospace">transferFrom(encBid)</text>
        <rect x="12" y="100" width="168" height="22" rx="5" fill="#1e293b" />
        <text x="20" y="115" fill="#86efac" fontSize="10" fontFamily="monospace">Phantom-Bid Safe: {auction.bids.length} bids</text>
      </g>

      {/* Stage 2: FHEVM Homomorphic Vickrey Circuit */}
      <g transform="translate(250, 22)">
        <rect width="218" height="146" rx="10" fill="#111827" stroke={activeStep >= 1 ? 'url(#accentGrad)' : '#334155'} strokeWidth="1.8" />
        <text x="14" y="24" fill="#38bdf8" fontSize="11" fontWeight="700" fontFamily="monospace">2. ZAMA FHEVM CIRCUIT</text>
        <text x="14" y="46" fill="#e2e8f0" fontSize="11.5" fontWeight="600">Branchless {auction.mode} Ranking</text>
        <text x="14" y="68" fill="#cbd5e1" fontSize="10.5" fontFamily="monospace">meets = (bid &gt; 0) &amp;&amp; (bid &gt;= R)</text>
        <text x="14" y="86" fill="#cbd5e1" fontSize="10.5" fontFamily="monospace">hi = select(beats1, bid, hi)</text>
        <text x="14" y="104" fill="#cbd5e1" fontSize="10.5" fontFamily="monospace">2nd = select(beats1, oldHi, ...)</text>
        <rect x="12" y="116" width="194" height="20" rx="5" fill="#172554" />
        <text x="20" y="130" fill="#93c5fd" fontSize="9.5" fontFamily="monospace">ZERO Plaintext Leak · O(1) HCU</text>
      </g>

      {/* Stage 3: Confidential Settlement */}
      <g transform="translate(508, 28)">
        <rect width="198" height="134" rx="10" fill="#111827" stroke={activeStep >= 2 ? '#22c55e' : '#334155'} strokeWidth="1.6" />
        <text x="14" y="24" fill="#4ade80" fontSize="11" fontWeight="700" fontFamily="monospace">3. CONFIDENTIAL SETTLE</text>
        <text x="14" y="48" fill="#e2e8f0" fontSize="12" fontWeight="600">Private Clearing &amp; Refunds</text>
        <text x="14" y="70" fill="#94a3b8" fontSize="10" fontFamily="monospace">Clearing ({role}):</text>
        <text x="14" y="86" fill={canSeeClearing || isRoleWinner ? '#4ade80' : '#f472b6'} fontSize="10.5" fontFamily="monospace">{clearingLabel}</text>
        <rect x="12" y="100" width="174" height="22" rx="5" fill="#1e293b" />
        <text x="20" y="115" fill="#fde047" fontSize="9.8" fontFamily="monospace">Loser paidPrice = 0 (Hidden)</text>
      </g>

      {/* Stage 4: KMS Lot Delivery */}
      <g transform="translate(742, 28)">
        <rect width="160" height="134" rx="10" fill="#111827" stroke={activeStep >= 3 ? '#38bdf8' : '#334155'} strokeWidth="1.6" />
        <text x="12" y="24" fill="#38bdf8" fontSize="11" fontWeight="700" fontFamily="monospace">4. KMS DELIVERY</text>
        <text x="12" y="48" fill="#e2e8f0" fontSize="11.5" fontWeight="600">FHE.checkSignatures</text>
        <text x="12" y="70" fill="#94a3b8" fontSize="10" fontFamily="monospace">Winner Only:</text>
        <text x="12" y="86" fill="#38bdf8" fontSize="10" fontFamily="monospace">{winnerLabel}</text>
        <rect x="10" y="100" width="140" height="22" rx="5" fill="#1e293b" />
        <text x="16" y="115" fill="#e2e8f0" fontSize="9.8" fontFamily="monospace">{auction.saleAmount}</text>
      </g>

      {/* Footer status bar */}
      <text x="20" y="192" fill="#64748b" fontSize="10.5" fontFamily="monospace">
        VIEWING THROUGH ACL LENS: [{role.toUpperCase()}] · BSC TESTNET CHAIN ID 97 · RELAYER: relayer.testnet.zama.org
      </text>
    </svg>
  );
};

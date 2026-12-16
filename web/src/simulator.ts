export type ClearingMode = 'Vickrey' | 'FirstPrice';
export type AuctionPhase = 'Open' | 'Finalized' | 'Settled';
export type ViewerRole = 'Public' | 'Seller' | 'Alice' | 'Bob' | 'Carol' | 'Auditor' | 'Attacker';

export interface SimBid {
  bidder: 'Alice' | 'Bob' | 'Carol' | 'Attacker';
  requestedAmount: number;
  cUsdcBalanceBefore: number;
  actualDeposited: number; // Mirrors ERC-7984 silent 0-transfer if requested > balance
  handle: string;
  refundClaimed: boolean;
  paidPrice: number;
  refundAmount: number;
}

export interface SimAuction {
  id: number;
  title: string;
  saleAsset: string;
  saleAmount: string;
  mode: ClearingMode;
  phase: AuctionPhase;
  reservePrice: number;
  reserveHandle: string;
  highestBid: number;
  secondHighestBid: number;
  winner: 'Alice' | 'Bob' | 'Carol' | 'Attacker' | null;
  winnerHandle: string;
  clearingPrice: number;
  clearingHandle: string;
  auditorEnabled: boolean;
  bids: SimBid[];
  trace: string[];
}

export function fakeHandle(seed: string): string {
  let h1 = 0xdeadbeef ^ seed.length;
  let h2 = 0x41c6ce57 ^ seed.length;
  for (let i = 0; i < seed.length; i++) {
    const ch = seed.charCodeAt(i);
    h1 = Math.imul(h1 ^ ch, 2654435761);
    h2 = Math.imul(h2 ^ ch, 1597334677);
  }
  const hex = (n: number) => (n >>> 0).toString(16).padStart(8, '0');
  return '0x' + hex(h1) + hex(h2) + hex(h1 ^ h2) + hex(Math.imul(h1, 31)) + '...e64';
}

export function createInitialAuction(): SimAuction {
  return {
    id: 1,
    title: 'Treasury Lot #01 — 10,000 TBILL Sealed-Bid Block',
    saleAsset: 'TBILL (ERC-20)',
    saleAmount: '10,000 TBILL',
    mode: 'Vickrey',
    phase: 'Open',
    reservePrice: 200,
    reserveHandle: fakeHandle('reserve:200:lot1'),
    highestBid: 0,
    secondHighestBid: 0,
    winner: null,
    winnerHandle: fakeHandle('winner:0x0'),
    clearingPrice: 0,
    clearingHandle: fakeHandle('clearing:0'),
    auditorEnabled: true,
    bids: [],
    trace: [
      'createAuction() -> Escrowed 10,000 TBILL; encryptedReserve stored as euint64 handle (ACL: Seller, Auditor)',
    ],
  };
}

export function simPlaceBid(
  a: SimAuction,
  bidder: 'Alice' | 'Bob' | 'Carol' | 'Attacker',
  requestedAmount: number,
  cUsdcBalance: number
): SimAuction {
  if (a.phase !== 'Open') return a;
  if (a.bids.some((b) => b.bidder === bidder)) return a;

  // Faithful ERC-7984 semantics: insufficient balance silently transfers 0 (no revert!)
  const actualDeposited = requestedAmount <= cUsdcBalance ? requestedAmount : 0;
  const meetsReserve = actualDeposited > 0 && actualDeposited >= a.reservePrice;
  const beatsHighest = meetsReserve && actualDeposited > a.highestBid;
  const beatsSecond = meetsReserve && actualDeposited > a.secondHighestBid;

  const nextSecond = beatsHighest
    ? a.highestBid
    : beatsSecond
      ? actualDeposited
      : a.secondHighestBid;
  const nextHighest = beatsHighest ? actualDeposited : a.highestBid;
  const nextWinner = beatsHighest ? bidder : a.winner;

  const bidRec: SimBid = {
    bidder,
    requestedAmount,
    cUsdcBalanceBefore: cUsdcBalance,
    actualDeposited,
    handle: fakeHandle(`bid:${bidder}:${requestedAmount}:${a.bids.length}`),
    refundClaimed: false,
    paidPrice: 0,
    refundAmount: 0,
  };

  const note =
    actualDeposited === 0 && requestedAmount > 0
      ? `placeBid(${bidder}) -> ERC-7984 silent zero-transfer! actualBid=0 (balance ${cUsdcBalance} < ${requestedAmount}) -> FHE.gt(0,0)=false -> Phantom bid neutralized!`
      : `placeBid(${bidder}) -> Pulled actualBid via ERC-7984; branchless FHE.select updated encrypted leaderboard (ZERO plaintext leaked)`;

  return {
    ...a,
    highestBid: nextHighest,
    secondHighestBid: nextSecond,
    winner: nextWinner,
    winnerHandle: fakeHandle(`winner:${nextWinner ?? '0x0'}:${a.bids.length + 1}`),
    bids: [...a.bids, bidRec],
    trace: [...a.trace, note],
  };
}

export function simFinalize(a: SimAuction): SimAuction {
  if (a.phase !== 'Open') return a;
  const hasQualifying = a.winner !== null;
  let raw = 0;
  if (a.mode === 'Vickrey') {
    const floor = Math.max(a.secondHighestBid, a.reservePrice);
    raw = floor === 0 ? a.highestBid : floor;
  } else {
    raw = a.highestBid;
  }
  const clearingPrice = hasQualifying ? raw : 0;
  return {
    ...a,
    phase: 'Finalized',
    clearingPrice,
    clearingHandle: fakeHandle(`clearing:${clearingPrice}:${a.mode}`),
    trace: [
      ...a.trace,
      `finalizeAuction() -> Computed encrypted clearingPrice (${a.mode}); paid Seller confidentially in cUSDCMock; opened ONLY encryptedWinner to Zama KMS.`,
    ],
  };
}

export function simClaimAllRefunds(a: SimAuction): SimAuction {
  if (a.phase === 'Open') return a;
  const bids = a.bids.map((b) => {
    if (b.refundClaimed) return b;
    const isWin = a.winner === b.bidder;
    const paidPrice = isWin ? a.clearingPrice : 0;
    const refundAmount = b.actualDeposited - paidPrice;
    return { ...b, refundClaimed: true, paidPrice, refundAmount };
  });
  return {
    ...a,
    bids,
    trace: [
      ...a.trace,
      'claimRefund() -> Branchless FHE.sub(depositedBid, select(isWinner, clearingPrice, 0)) executed for all bidders. Losers decrypt paidPrice=0.',
    ],
  };
}

export function simResolveKms(a: SimAuction): SimAuction {
  if (a.phase !== 'Finalized') return a;
  const recipient = a.winner ?? 'Seller (reserve unmet)';
  return {
    ...a,
    phase: 'Settled',
    trace: [
      ...a.trace,
      `resolveLotDelivery() -> FHE.checkSignatures(winnerHandle, kmsProof) PASSED -> Delivered ${a.saleAmount} to ${recipient}.`,
    ],
  };
}

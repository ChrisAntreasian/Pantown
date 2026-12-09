# Phase 2 directional brief — Loans (DRAFT, not tickets)

_Status: directional sketch only. Per `roadmap.md`: "re-rank after every MVP milestone
review — feedback beats planning." **No tickets will be written for this until after
playtest 1.** This doc exists so there is something concrete to react to._

## Why loans, and why Phase 2

Rent gives players a passive reason to *keep* ink deployed. Loans give them a reason to
*leverage* it: borrow tokens now against ink collateral, use tokens for claims/auctions
or (later) the community bank, repay with interest — or default and lose the deployed
ink. It deepens the economy without touching the canvas loop, which is why it's the
leading Phase 2 candidate. It may be re-ranked against PvP battles or the community
bank after playtest.

## Core mechanics sketch (to be tuned, not locked)

- **Collateral:** player pledges deployed ink (or a wallet portion — open question) as
  collateral; borrows tokens at a bank-set rate (`loan_interest_percent`, parameter).
- **Repayment:** principal + interest in tokens, any time before maturity. Interest is a
  sink; collateral stays pledged (still earning rent? — open question, see below).
- **Default:** at maturity, unrepaid loans liquidate — the bank reclaims the collateral
  ink (burns it or returns it to treasury; open question). This is the *only* sanctioned
  way player ink is destroyed outside boss events, and it must stay gentle
  (`concept.md` §9: "keep it gentle... ultimately under control of the bank").
- **Banker controls:** rate, collateral ratio, maturity window, liquidation severity —
  all `bank_parameters` (principle 13). No hard-coded numbers.

## Open questions (for Chris, after playtest)

1. Collateral = deployed ink only, or wallet ink too? (Deployed-only ties loans to the
   canvas and prevents "borrow against nothing"; wallet-only is simpler.)
2. Does pledged ink keep earning rent while pledged? (Yes = loans are nearly free money
   with extra steps; No = pledging has a real cost. Lean: reduced rent, not zero.)
3. Liquidation: burn collateral, or treasury-resell? (Burn is cleaner and deflationary.)
4. Who can borrow — anyone, or badge-gated / home-base-holders first? (Sybil angle:
   loans + magic-link accounts = farming risk; badge gate may be the natural brake.)
5. Loan limits per player (integer caps, parameter) to prevent whale dynamics early.

## Dependencies & sequencing (if it survives the re-rank)

- Needs: MVP economy stable (tickets 001–010 done), tax/rent parameters tuned from
  playtest. Likely 2–3 tickets: schema+RPCs, liquidation job+UI, dashboard/limits.
- Must NOT ship before the base loop is fun — loans on a loop nobody likes just accelerates
  churn.

## Explicitly NOT in this brief

- Tickets (see status above). Community-bank rate governance (Phase 4, pairs with loans
  later). PvP battles (Phase 3 candidate). Ink taps (event-only concept).
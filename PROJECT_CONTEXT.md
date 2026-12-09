# RestoFlow Project Context

This file is the compact, durable handoff for anyone continuing RestoFlow. Treat it as the project source of truth until more detailed requirements are added. Update it when decisions change; do not rely on chat history alone.

## Goal

Build a cloud-based, multi-tenant restaurant operations SaaS that connects front-of-house, kitchen, billing, accounting, inventory, and owner reporting in one system.

## Product scope from the supplied workflow document

- Roles include owner, restaurant admin, manager, cashier, waiter, kitchen staff, accountant, investor, platform admin, AI assistant, and QR customer.
- Main operating flow: opening and purchases → seat a guest or start a QR session → place orders and create kitchen tickets (KOTs) → prepare and serve → bill and pay → reset table → account for transactions → close the day.
- QR ordering should support waiter-assisted, hybrid, and waiter-free modes. The source requirements call for signed/rotating table tokens, table-scoped guest access, open-session restrictions, rate limits, and optional waiter approval.
- Business areas include floor and table management, orders, kitchen operations, billing, GST/accounting, inventory, analytics, investor access, and platform administration.
- Security requirements include tenant isolation, database-enforced permissions/RLS, audit logs, registered devices, session expiry, and additional approval for sensitive actions.
- GST rates, thresholds, and accounting behavior need review by a qualified chartered accountant before launch.

## Confirmed initial direction

- Target independent single-outlet restaurants first.
- Start with a responsive web app / PWA.
- Offline billing is required in the MVP.
- Start accounting with basic GST reports and exports; have a qualified chartered accountant review tax behavior before launch.
- Initial QR workflow is waiter-free; require staff approval for the first guest order in each table session.
- Use React + TypeScript + Supabase. The detailed backend/service boundaries and integrations still need design.
- Keep project history in local Git. No remote backup has been requested.

## Decisions still needed

- Pricing model and pilot restaurants.
- Detailed offline billing guarantees, sync/conflict handling, and supported device/printer behavior.
- Backend/service boundaries, payment and messaging integrations, and thermal-printer approach.

## Current implementation status

- Supabase auth supports sign-up/sign-in; a first-time owner can create a restaurant workspace.
- The Owner phase manages kitchen stations, item routing and prep targets, modifier groups/options, availability, table/waiter labels, order creation, team access, and ticket follow-up.
- The Kitchen phase receives per-station tickets through Supabase Realtime, shows item modifiers/notes and prep timers, and supports queued → preparing → ready → served, partial service, reasoned cancellation, out-of-stock updates, and manager-approved wastage logging after cooking starts.
- The Floor phase manages floors/tables, open table sessions, QR tokens, and guest service requests. `GuestPhase` opens short-lived guest access from a table QR, loads a scoped menu, builds a cart with modifier validation, submits idempotent orders, and polls order/kitchen status.
- The first guest order in a table session is queued for approval by an owner/admin/manager/waiter; approved orders use the existing order/KOT creation path. Later guest orders are sent directly to the kitchen.
- Waiters can take a manual order from the active table session in the Floor phase. The order RPC verifies restaurant role and that the table session is still open, creates the order and kitchen tickets atomically, supports idempotent retry, and stores the staff profile display name so owners can identify who took the order in Recent Orders. Managers/waiters see pre-tax order subtotal on the table; owners see per-order subtotal in Recent Orders; invoices show subtotal and taxes. Sign-up now distinguishes staff from owners; staff accounts can wait for an owner to grant membership without creating a restaurant, and existing unassigned accounts can switch to staff access. Waiter accounts use a floor-only portal, can mark ready items served from their table cards, and can close table sessions; they do not have kitchen or billing navigation.
- Owners/admins can add a named waiter profile (display name and optional phone) linked to an already registered, confirmed user account. Waiters use that profile name for order attribution. Generated table QR codes can be downloaded as PNG from the Floor phase.
- Billing now supports seller/invoice profile settings, effective-dated per-menu-item tax rates, item/quantity allocation across multiple checks, equal-share tracking, and manually recorded cash/card/UPI payments. Closed table sessions appear in the owner payment-collection queue with unbilled subtotal and open invoice balance; the Payments & billing navigation shows a live pending count. Owners can issue bills, record payment, and print/save an invoice as PDF through the browser print dialog. Waiters cannot read invoices or use the bill-issue RPC. Rates and invoice tax amounts are snapshotted at issue time; no GST rates are assumed. The SQL has not been applied or live-tested, and a qualified chartered accountant must validate tax treatment before production use.
- Migrations are `supabase/migrations/20261207150000_owner_kitchen_workflow.sql` (base tenant/RLS/order flow), `supabase/migrations/20261207213500_complete_kitchen_operations.sql` (stations, modifiers, per-item states, multi-station KOTs, timers, cancellation/wastage), `supabase/migrations/20261207221500_floor_table_sessions.sql` (floor/table sessions, guest QR, service requests, and QR orders), `supabase/migrations/20261207232000_billing_foundation.sql` (invoice profiles, tax rates, invoice snapshots, payments, and billing RPCs), `supabase/migrations/20261208094500_waiter_table_order_flow.sql` (waiter orders tied to open table sessions with idempotent submission), `supabase/migrations/20261208102000_waiter_staff_profiles.sql` (waiter profiles and owner/admin profile creation), and `supabase/migrations/20261208110000_owner_session_payment_collection.sql` (closed-session payment count, billing-role restrictions, and waiter read restrictions). Apply them in that order.
- The latest reported runtime error is that `public.restaurant_memberships` is missing from the connected Supabase project's schema cache. Confirm locally that the URL and publishable key target the intended project, then apply the ordered migrations there. Do not share or commit credentials; live auth, RLS, RPC, Realtime, and workflow behavior remain unverified until tested.
- Offline billing is still unimplemented; service-worker caching is only for the application shell, and durable transaction storage, sync, conflict handling, offline invoice numbering, and recovery behavior remain to be designed. Refunds/credit notes, gateways, thermal printing, accounting journals, discounts/service charges, inventory deduction, and day-end close are also future work.
- `npm run build` and `npm run lint` pass for the frontend including Billing and waiter table ordering. The owner session payment queue and waiter portal restriction are implemented but remain unverified against the connected Supabase database.
- The source workflow PDF is backed up at `docs/source/Restaurant_Management_SaaS_Full_Workflow_Document.pdf`. Consult its detailed requirements before implementing workflows not fully captured here.

## Recommended next milestones

1. Verify the Supabase URL/key pairing locally, apply all six migrations in order, and test owner/waiter/guest/cashier/accountant flows with separate accounts.
2. Add database integration tests for tenant isolation, QR token/session expiry, guest-order idempotency, first-order approval, modifier price snapshots, station routing, billing idempotency, item allocation, tax rounding, equal-share payment limits, and invoice sequencing.
3. Have a qualified chartered accountant review GST registration, place-of-supply, invoice, and tax behavior before production use.
4. Design and test durable offline billing and synchronization before treating billing as fully complete.
5. Add refunds/credit notes, inventory deduction, accounting exports/journals, gateways, and day-end close against the source workflow.

## Continuity and token-budget practice

- Read this file first when starting a new agent/session, then inspect the repository and the relevant detailed requirements.
- Keep this file short and stable. Put detailed, actively maintained requirements in focused documentation only when needed.
- At each meaningful milestone, update implementation status, decisions, and next concrete task here so a new agent can resume without replaying the full conversation.
- Before making product or architecture assumptions, record the assumption or ask for a decision. Clearly distinguish confirmed requirements from proposals.
- The project is initialized as a local Git repository. Keep `.env.local` and all credentials out of commits; no remote backup is configured.

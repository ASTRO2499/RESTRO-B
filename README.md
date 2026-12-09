# RestoFlow

RestoFlow is a multi-tenant restaurant operations SaaS. Its initial target is independent single-outlet restaurants, with a responsive PWA and offline billing included in the MVP.

## Current status

The Owner → Kitchen slice includes station routing, prep-time targets, modifier groups/options, multi-station KOT creation, per-item kitchen states and timers, cancellations with wastage logging after cooking starts, and out-of-stock controls. The floor/QR milestone adds floor and table sessions, rotating table QR access, guest service requests, menu/cart ordering, first-order staff approval, and kitchen order tracking. Waiters use a floor-only portal to take orders, mark ready items served, and close sessions; owners see closed sessions awaiting billing/payment, receive a live count in the Payments & billing tab, issue invoices, record payment, and print or save invoices as PDF. The billing foundation adds configurable invoice identity and per-item effective-dated tax, item/quantity and equal-share bills, and manual cash/card/UPI payments.

The latest reported Supabase error is that `public.restaurant_memberships` is missing from the connected project's schema cache. Verify the project URL/key pairing and apply all migrations below to that same project. Billing and waiter-order SQL/UI are implemented but not database-validated; GST treatment must be reviewed by a qualified chartered accountant before production use.

Read [PROJECT_CONTEXT.md](./PROJECT_CONTEXT.md) before making product or architecture changes. It records confirmed decisions, unresolved requirements, and continuity notes for future agents. The full source workflow document is backed up at `docs/source/Restaurant_Management_SaaS_Full_Workflow_Document.pdf`.

## Run the frontend

```powershell
cd web
npm install
npm run dev
```

### Configure Supabase

1. Create a Supabase project and open its SQL Editor.
2. On a fresh Supabase project, you can run the complete [RestoFlow SQL setup](./supabase/RESTOFLOW_FULL_SETUP.sql) once in the SQL Editor. Do not run that bundle on a project where any of its migrations were already applied. For an existing or partially migrated project, apply only the missing files from [the migration folder](./supabase/migrations), in order: Owner–Kitchen base, kitchen operations, floor/table QR, billing foundation, waiter table orders, waiter staff profiles, then owner session payment collection.
3. Copy `web/.env.example` to `web/.env.local` and set `VITE_SUPABASE_URL` and `VITE_SUPABASE_PUBLISHABLE_KEY` from the project settings.
4. Restart the dev server, create an owner account, and create its restaurant workspace.
5. Add kitchen stations, route menu items, and configure their prep times and modifiers in the Owner phase.
6. To connect staff, have them choose **Join a restaurant as staff** when creating an account and confirm their email. They can then give that email to the owner, who adds it with the correct role in **Connect restaurant staff**. Waiters land in the floor-only portal; accounts that already reached owner setup can choose **I’m joining as staff** instead.
7. Configure floors and tables in the Floor phase, open a table session, enable its QR code, and rotate the token to display the guest link. The initial workflow uses waiter-free QR ordering with staff approval required for the first guest order in a table session.
8. Configure the restaurant billing profile and accountant-approved rates in Payments & billing. Closed table sessions appear in the payment collection queue; generate an invoice, record manual payment, and use **Print / save PDF** to download a PDF from the browser print dialog.

Never put a Supabase service-role key in the browser or commit local environment files. Tenant membership and authorization are enforced in the database with row-level security and restricted RPC functions.

## Validate

```powershell
cd web
npm run build
npm run lint
```

The PWA service worker caches the application shell. That alone does **not** implement offline billing; offline transactions, durable local storage, synchronization, conflict handling, and safe offline invoice numbering remain unimplemented. Refunds/credit notes, payment gateways, thermal printing, accounting journals, discounts/service charges, and day-end close are also future work.

## Local backup

This project uses local Git history. Check `git status` regularly and commit coherent milestones. Configure a separate remote only if off-device backup is needed.

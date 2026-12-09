import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database, RestaurantRole } from '../lib/database.types'

type BillingPhaseProps = {
  supabase: SupabaseClient<Database>
  restaurantId: string
  role: RestaurantRole
}

type BillingProfile = Database['public']['Tables']['restaurant_billing_profiles']['Row']
type MenuItem = Database['public']['Tables']['menu_items']['Row']
type TaxRate = Database['public']['Tables']['menu_item_tax_rates']['Row']
type Order = Database['public']['Tables']['orders']['Row']
type OrderItem = Database['public']['Tables']['order_items']['Row']
type TableSession = Database['public']['Tables']['table_sessions']['Row']
type Bill = Database['public']['Tables']['bills']['Row']
type BillItem = Database['public']['Tables']['bill_items']['Row']
type BillPayment = Database['public']['Tables']['bill_payments']['Row']

type BillingScope = {
  key: string
  label: string
  orderIds: string[]
}

type PaymentDraft = {
  amount: string
  method: 'cash' | 'card' | 'upi'
  shareNumber: string
  reference: string
  idempotencyKey: string
}

const currency = new Intl.NumberFormat('en-IN', {
  style: 'currency',
  currency: 'INR',
})

const registrationLabels: Record<BillingProfile['registration_type'], string> = {
  regular: 'Regular GST registration',
  composition: 'Composition scheme',
  unregistered: 'Unregistered',
}

function getToday() {
  return new Date().toISOString().slice(0, 10)
}

function getErrorMessage(error: unknown, fallback: string) {
  if (error instanceof Error) return error.message
  if (typeof error === 'object' && error !== null && 'message' in error && typeof error.message === 'string') {
    return error.message
  }
  return fallback
}

function getShareAmount(totalMinor: number, shareCount: number, shareNumber: number) {
  const base = Math.floor(totalMinor / shareCount)
  const remainder = totalMinor % shareCount
  return base + (shareNumber <= remainder ? 1 : 0)
}

export function BillingPhase({ supabase, restaurantId, role }: BillingPhaseProps) {
  const [profile, setProfile] = useState<BillingProfile | null>(null)
  const [menuItems, setMenuItems] = useState<MenuItem[]>([])
  const [taxRates, setTaxRates] = useState<TaxRate[]>([])
  const [orders, setOrders] = useState<Order[]>([])
  const [orderItems, setOrderItems] = useState<OrderItem[]>([])
  const [closedSessions, setClosedSessions] = useState<TableSession[]>([])
  const [bills, setBills] = useState<Bill[]>([])
  const [billItems, setBillItems] = useState<BillItem[]>([])
  const [payments, setPayments] = useState<BillPayment[]>([])
  const [selectedScopeKey, setSelectedScopeKey] = useState('')
  const [itemQuantities, setItemQuantities] = useState<Record<string, string>>({})
  const [splitType, setSplitType] = useState<'none' | 'items' | 'equal'>('none')
  const [splitCount, setSplitCount] = useState('2')
  const [customerName, setCustomerName] = useState('')
  const [customerPhone, setCustomerPhone] = useState('')
  const [customerGstin, setCustomerGstin] = useState('')
  const [customerStateCode, setCustomerStateCode] = useState('')
  const [issueKey, setIssueKey] = useState('')
  const [issueFingerprint, setIssueFingerprint] = useState('')
  const [paymentDrafts, setPaymentDrafts] = useState<Record<string, PaymentDraft>>({})
  const [legalName, setLegalName] = useState('')
  const [tradeName, setTradeName] = useState('')
  const [gstin, setGstin] = useState('')
  const [stateCode, setStateCode] = useState('')
  const [registrationType, setRegistrationType] = useState<BillingProfile['registration_type']>('unregistered')
  const [businessAddress, setBusinessAddress] = useState('')
  const [invoicePrefix, setInvoicePrefix] = useState('RF')
  const [financialYearStartMonth, setFinancialYearStartMonth] = useState('4')
  const [timezone, setTimezone] = useState('Asia/Kolkata')
  const [taxMenuItemId, setTaxMenuItemId] = useState('')
  const [taxRatePercent, setTaxRatePercent] = useState('')
  const [taxInclusive, setTaxInclusive] = useState(false)
  const [hsnSacCode, setHsnSacCode] = useState('')
  const [taxEffectiveFrom, setTaxEffectiveFrom] = useState(getToday)
  const [loading, setLoading] = useState(true)
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [printingBillId, setPrintingBillId] = useState<string | null>(null)
  const [errorMessage, setErrorMessage] = useState('')
  const [notice, setNotice] = useState('')

  const canManageBilling = role === 'owner' || role === 'admin' || role === 'manager'
  const canIssueBill = canManageBilling || role === 'cashier'
  const canRecordPayment = canManageBilling || role === 'cashier'

  const loadBillingData = useCallback(async () => {
    try {
      const [profileResult, menuResult, taxRateResult, orderResult, billResult, sessionResult] = await Promise.all([
        supabase
          .from('restaurant_billing_profiles')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .single(),
        supabase
          .from('menu_items')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('name'),
        supabase
          .from('menu_item_tax_rates')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('effective_from', { ascending: false }),
        supabase
          .from('orders')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .neq('status', 'cancelled')
          .order('created_at', { ascending: false })
          .limit(200),
        supabase
          .from('bills')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('created_at', { ascending: false })
          .limit(200),
        supabase
          .from('table_sessions')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .not('closed_at', 'is', null)
          .order('closed_at', { ascending: false })
          .limit(200),
      ])

      if (profileResult.error) throw profileResult.error
      if (menuResult.error) throw menuResult.error
      if (taxRateResult.error) throw taxRateResult.error
      if (orderResult.error) throw orderResult.error
      if (billResult.error) throw billResult.error
      if (sessionResult.error) throw sessionResult.error

      const orderIds = orderResult.data.map((order) => order.id)
      const billIds = billResult.data.map((bill) => bill.id)
      const [orderItemResult, billItemResult, paymentResult] = await Promise.all([
        orderIds.length > 0
          ? supabase.from('order_items').select('*').eq('restaurant_id', restaurantId).in('order_id', orderIds)
          : Promise.resolve({ data: [], error: null }),
        billIds.length > 0
          ? supabase.from('bill_items').select('*').eq('restaurant_id', restaurantId).in('bill_id', billIds)
          : Promise.resolve({ data: [], error: null }),
        billIds.length > 0
          ? supabase.from('bill_payments').select('*').eq('restaurant_id', restaurantId).in('bill_id', billIds)
          : Promise.resolve({ data: [], error: null }),
      ])

      if (orderItemResult.error) throw orderItemResult.error
      if (billItemResult.error) throw billItemResult.error
      if (paymentResult.error) throw paymentResult.error

      const loadedProfile = profileResult.data
      setProfile(loadedProfile)
      setMenuItems(menuResult.data)
      setTaxRates(taxRateResult.data)
      setOrders(orderResult.data)
      setOrderItems(orderItemResult.data)
      setClosedSessions(sessionResult.data)
      setBills(billResult.data)
      setBillItems(billItemResult.data)
      setPayments(paymentResult.data)
      setLegalName(loadedProfile.legal_name)
      setTradeName(loadedProfile.trade_name)
      setGstin(loadedProfile.gstin ?? '')
      setStateCode(loadedProfile.state_code ?? '')
      setRegistrationType(loadedProfile.registration_type)
      setBusinessAddress(loadedProfile.address)
      setInvoicePrefix(loadedProfile.invoice_prefix)
      setFinancialYearStartMonth(String(loadedProfile.financial_year_start_month))
      setTimezone(loadedProfile.timezone)
      setTaxMenuItemId((current) => current || menuResult.data[0]?.id || '')
      setErrorMessage('')
    } catch (error) {
      setErrorMessage(getErrorMessage(error, 'Could not load billing data.'))
    } finally {
      setLoading(false)
    }
  }, [restaurantId, supabase])

  useEffect(() => {
    let active = true
    queueMicrotask(() => {
      if (active) void loadBillingData()
    })
    const channel = supabase
      .channel(`billing-${restaurantId}`)
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'bills',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadBillingData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'bill_payments',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadBillingData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'table_sessions',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadBillingData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'orders',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadBillingData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'order_items',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadBillingData())
      .subscribe()

    return () => {
      active = false
      void supabase.removeChannel(channel)
    }
  }, [loadBillingData, restaurantId, supabase])

  useEffect(() => {
    if (!printingBillId) return

    document.body.classList.add('printing-bill')
    const handleAfterPrint = () => setPrintingBillId(null)
    window.addEventListener('afterprint', handleAfterPrint)
    const timeout = window.setTimeout(() => window.print(), 100)

    return () => {
      window.clearTimeout(timeout)
      window.removeEventListener('afterprint', handleAfterPrint)
      document.body.classList.remove('printing-bill')
    }
  }, [printingBillId])

  const scopes = useMemo(() => {
    const grouped = new Map<string, BillingScope>()
    for (const order of orders) {
      const key = order.table_session_id ?? `order:${order.id}`
      const existing = grouped.get(key)
      if (existing) {
        existing.orderIds.push(order.id)
      } else {
        grouped.set(key, {
          key,
          label: order.table_session_id
            ? `${order.table_label} · table session`
            : `${order.table_label} · order #${order.display_number}`,
          orderIds: [order.id],
        })
      }
    }
    return [...grouped.values()]
  }, [orders])

  const selectedScope = scopes.find((scope) => scope.key === selectedScopeKey) ?? null
  const visibleOrderItems = selectedScope
    ? orderItems.filter((item) => selectedScope.orderIds.includes(item.order_id))
    : []

  function getBilledQuantity(orderItemId: string) {
    return billItems
      .filter((item) => item.order_item_id === orderItemId)
      .filter((item) => bills.find((bill) => bill.id === item.bill_id)?.status !== 'void')
      .reduce((total, item) => total + item.quantity, 0)
  }

  function getRemainingQuantity(item: OrderItem) {
    if (item.kitchen_status === 'cancelled') return 0
    return Math.max(0, item.quantity - getBilledQuantity(item.id))
  }

  const selectedAllocations = visibleOrderItems.flatMap((item) => {
    const remaining = getRemainingQuantity(item)
    const value = itemQuantities[item.id] ?? String(remaining)
    const quantity = Number(value)
    if (!Number.isInteger(quantity) || quantity <= 0 || quantity > remaining) return []
    return [{ order_item_id: item.id, quantity }]
  })
  const allocationsValid = visibleOrderItems.every((item) => {
    const quantity = Number(itemQuantities[item.id] ?? String(getRemainingQuantity(item)))
    return Number.isInteger(quantity) && quantity >= 0 && quantity <= getRemainingQuantity(item)
  })

  async function saveProfile(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setBusyAction('save-profile')
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('save_restaurant_billing_profile', {
        p_restaurant_id: restaurantId,
        p_legal_name: legalName.trim(),
        p_trade_name: tradeName.trim(),
        p_gstin: gstin.trim().toUpperCase() || null,
        p_state_code: stateCode.trim() || null,
        p_registration_type: registrationType,
        p_address: businessAddress.trim(),
        p_invoice_prefix: invoicePrefix.trim(),
        p_financial_year_start_month: Number(financialYearStartMonth),
        p_timezone: timezone.trim(),
      })
      if (error) throw error
      setNotice('Billing profile saved.')
      await loadBillingData()
    } catch (error) {
      setErrorMessage(getErrorMessage(error, 'Could not save billing profile.'))
    } finally {
      setBusyAction(null)
    }
  }

  async function saveTaxRate(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const taxPercent = Number(taxRatePercent)
    if (!taxMenuItemId || !Number.isFinite(taxPercent) || taxPercent < 0 || taxPercent > 100) {
      setErrorMessage('Choose an item and enter a tax rate between 0 and 100%.')
      return
    }

    setBusyAction('save-tax')
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('set_menu_item_tax_rate', {
        p_menu_item_id: taxMenuItemId,
        p_tax_rate_bps: Math.round(taxPercent * 100),
        p_price_includes_tax: taxInclusive,
        p_hsn_sac_code: hsnSacCode.trim() || null,
        p_effective_from: taxEffectiveFrom,
      })
      if (error) throw error
      setNotice('Effective-dated item tax rate saved.')
      setTaxRatePercent('')
      setHsnSacCode('')
      setTaxEffectiveFrom(getToday())
      await loadBillingData()
    } catch (error) {
      setErrorMessage(getErrorMessage(error, 'Could not save the item tax rate.'))
    } finally {
      setBusyAction(null)
    }
  }

  async function createBill(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!allocationsValid) {
      setErrorMessage('Bill quantities must be whole numbers between zero and the remaining quantity.')
      return
    }
    if (!selectedScope || selectedAllocations.length === 0) {
      setErrorMessage('Select at least one unbilled item quantity.')
      return
    }

    setBusyAction('create-bill')
    setErrorMessage('')
    setNotice('')
    const requestFingerprint = JSON.stringify({
      orderIds: selectedScope.orderIds,
      allocations: selectedAllocations,
      splitType,
      splitCount: splitType === 'equal' ? Number(splitCount) : 1,
      customerName: customerName.trim(),
      customerPhone: customerPhone.trim(),
      customerGstin: customerGstin.trim().toUpperCase() || null,
      customerStateCode: customerStateCode.trim() || null,
    })
    const idempotencyKey = issueKey && issueFingerprint === requestFingerprint ? issueKey : crypto.randomUUID()
    setIssueKey(idempotencyKey)
    setIssueFingerprint(requestFingerprint)
    try {
      const { error } = await supabase.rpc('issue_bill', {
        p_order_ids: selectedScope.orderIds,
        p_allocations: selectedAllocations,
        p_idempotency_key: idempotencyKey,
        p_split_type: splitType,
        p_split_count: splitType === 'equal' ? Number(splitCount) : 1,
        p_customer_name: customerName.trim(),
        p_customer_phone: customerPhone.trim(),
        p_customer_gstin: customerGstin.trim().toUpperCase() || null,
        p_customer_state_code: customerStateCode.trim() || null,
      })
      if (error) throw error
      setIssueKey('')
      setIssueFingerprint('')
      setItemQuantities({})
      setCustomerName('')
      setCustomerPhone('')
      setCustomerGstin('')
      setCustomerStateCode('')
      setSplitType('none')
      setNotice('Bill issued. Invoice number and tax values are fixed for this bill.')
      await loadBillingData()
    } catch (error) {
      setErrorMessage(getErrorMessage(error, 'Could not issue the bill.'))
    } finally {
      setBusyAction(null)
    }
  }

  function getBillPaidAmount(billId: string) {
    return payments
      .filter((payment) => payment.bill_id === billId)
      .reduce((total, payment) => total + payment.amount_minor, 0)
  }

  const collectionSessions = useMemo(() => closedSessions.flatMap((session) => {
    const sessionOrders = orders.filter((order) => order.table_session_id === session.id)
    if (sessionOrders.length === 0) return []

    const sessionOrderIds = new Set(sessionOrders.map((order) => order.id))
    const unbilledSubtotalMinor = orderItems
      .filter((item) => sessionOrderIds.has(item.order_id))
      .reduce((total, item) => {
        const billedQuantity = billItems
          .filter((billItem) => billItem.order_item_id === item.id)
          .filter((billItem) => bills.find((bill) => bill.id === billItem.bill_id)?.status !== 'void')
          .reduce((quantity, billItem) => quantity + billItem.quantity, 0)
        const remainingQuantity = item.kitchen_status === 'cancelled'
          ? 0
          : Math.max(0, item.quantity - billedQuantity)
        return total + remainingQuantity * item.unit_price_minor
      }, 0)
    const invoiceBalanceMinor = bills
      .filter((bill) => bill.table_session_id === session.id && bill.status === 'open')
      .reduce((total, bill) => {
        const paidAmount = payments
          .filter((payment) => payment.bill_id === bill.id)
          .reduce((amount, payment) => amount + payment.amount_minor, 0)
        return total + Math.max(0, bill.total_minor - paidAmount)
      }, 0)

    if (unbilledSubtotalMinor === 0 && invoiceBalanceMinor === 0) return []
    return [{
      id: session.id,
      label: sessionOrders[0].table_label || session.guest_label || 'Table session',
      orderIds: sessionOrders.map((order) => order.id),
      closedAt: session.closed_at,
      unbilledSubtotalMinor,
      invoiceBalanceMinor,
    }]
  }), [billItems, bills, closedSessions, orderItems, orders, payments])

  function prepareSessionBill(sessionId: string) {
    if (!scopes.some((scope) => scope.key === sessionId)) {
      setErrorMessage('Could not find billable orders for this closed session. Refresh billing and try again.')
      return
    }

    setSelectedScopeKey(sessionId)
    setItemQuantities({})
    setIssueKey('')
    window.setTimeout(() => {
      document.getElementById('billing-create-card')?.scrollIntoView({ behavior: 'smooth', block: 'center' })
    }, 0)
  }

  function focusOpenInvoices() {
    document.getElementById('billing-invoice-list')?.scrollIntoView({ behavior: 'smooth', block: 'start' })
  }

  function createPaymentDraft(bill: Bill): PaymentDraft {
    const paid = getBillPaidAmount(bill.id)
    const shareNumber = 1
    const amountMinor = bill.split_type === 'equal'
      ? getShareAmount(bill.total_minor, bill.split_count, shareNumber)
      : bill.total_minor - paid
    return {
      amount: (amountMinor / 100).toFixed(2),
      method: 'cash',
      shareNumber: String(shareNumber),
      reference: '',
      idempotencyKey: '',
    }
  }

  function getPaymentDraft(bill: Bill) {
    return paymentDrafts[bill.id] ?? createPaymentDraft(bill)
  }

  function updatePaymentDraft(bill: Bill, patch: Partial<PaymentDraft>) {
    const current = getPaymentDraft(bill)
    setPaymentDrafts((existing) => ({
      ...existing,
      [bill.id]: { ...current, ...patch, idempotencyKey: '' },
    }))
  }

  async function recordPayment(bill: Bill, paymentDraft?: PaymentDraft) {
    const draft = paymentDraft ?? getPaymentDraft(bill)
    const amountMinor = Math.round(Number(draft.amount) * 100)
    const shareNumber = bill.split_type === 'equal' ? Number(draft.shareNumber) : null
    if (!Number.isSafeInteger(amountMinor) || amountMinor <= 0) {
      setErrorMessage('Enter a payment amount greater than zero.')
      return
    }
    if (bill.split_type === 'equal' && (!Number.isInteger(shareNumber) || !shareNumber)) {
      setErrorMessage('Choose a share number for this equal split.')
      return
    }

    const idempotencyKey = draft.idempotencyKey || crypto.randomUUID()
    setBusyAction(`payment-${bill.id}`)
    setErrorMessage('')
    setNotice('')
    setPaymentDrafts((current) => ({
      ...current,
      [bill.id]: { ...draft, idempotencyKey },
    }))
    try {
      const { error } = await supabase.rpc('record_bill_payment', {
        p_bill_id: bill.id,
        p_amount_minor: amountMinor,
        p_method: draft.method,
        p_idempotency_key: idempotencyKey,
        p_share_number: shareNumber,
        p_reference: draft.reference.trim() || null,
      })
      if (error) throw error
      setPaymentDrafts((current) => {
        const next = { ...current }
        delete next[bill.id]
        return next
      })
      setNotice('Payment recorded.')
      await loadBillingData()
    } catch (error) {
      setErrorMessage(getErrorMessage(error, 'Could not record payment.'))
    } finally {
      setBusyAction(null)
    }
  }

  async function completePayment(bill: Bill) {
    if (bill.split_type === 'equal') return

    const balanceMinor = bill.total_minor - getBillPaidAmount(bill.id)
    if (!Number.isSafeInteger(balanceMinor) || balanceMinor <= 0) {
      setErrorMessage('This invoice has no remaining balance to collect.')
      return
    }

    const currentDraft = getPaymentDraft(bill)
    const fullBalance = (balanceMinor / 100).toFixed(2)
    const paymentDraft: PaymentDraft = {
      ...currentDraft,
      amount: fullBalance,
      idempotencyKey: Math.round(Number(currentDraft.amount) * 100) === balanceMinor
        ? currentDraft.idempotencyKey
        : '',
    }
    const confirmed = window.confirm(
      `Record the full remaining balance of ${currency.format(balanceMinor / 100)} as ${paymentDraft.method.toUpperCase()}?`,
    )
    if (!confirmed) return

    await recordPayment(bill, paymentDraft)
  }

  async function voidBill(bill: Bill) {
    const reason = window.prompt(`Why are you voiding invoice ${bill.invoice_number}?`)
    if (reason === null) return
    setBusyAction(`void-${bill.id}`)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('void_unpaid_bill', {
        p_bill_id: bill.id,
        p_reason: reason.trim(),
      })
      if (error) throw error
      setNotice(`${bill.invoice_number} was voided. Its number remains reserved.`)
      await loadBillingData()
    } catch (error) {
      setErrorMessage(getErrorMessage(error, 'Could not void the bill.'))
    } finally {
      setBusyAction(null)
    }
  }

  const activeTaxRate = (itemId: string) => taxRates.find((rate) => (
    rate.menu_item_id === itemId
    && rate.effective_from <= getToday()
    && (rate.effective_to === null || rate.effective_to >= getToday())
  ))

  if (loading) return <section className="phase-page"><p className="empty-copy">Loading billing…</p></section>

  return (
    <section className="phase-page">
      <div className="phase-heading">
        <div>
          <p className="section-eyebrow">BILLING PHASE</p>
          <h1>Invoices and payments</h1>
          <p>Issue itemized bills, split quantities or shares, and record cash, card, or UPI payments.</p>
        </div>
        <button className="plain-button" onClick={() => void loadBillingData()} type="button">Refresh billing</button>
      </div>

      {errorMessage && <p className="phase-message error" role="alert">{errorMessage}</p>}
      {notice && <p className="phase-message success" role="status">{notice}</p>}

      {canRecordPayment && (
        <article className="phase-card billing-collection-card">
          <div className="card-heading">
            <div><h2>Collect payment</h2><p>Closed table sessions needing an invoice or payment.</p></div>
            <span className="count-pill" aria-live="polite">{collectionSessions.length} due</span>
          </div>
          {collectionSessions.length === 0 ? (
            <p className="empty-copy">No closed sessions are awaiting payment.</p>
          ) : (
            <div className="billing-collection-list">
              {collectionSessions.map((session) => (
                <div className="billing-collection-row" key={session.id}>
                  <div className="billing-collection-session">
                    <strong>{session.label}</strong>
                    <small>Closed {session.closedAt ? new Date(session.closedAt).toLocaleString() : ''}</small>
                  </div>
                  <div className="billing-collection-amounts">
                    {session.invoiceBalanceMinor > 0 && (
                      <strong>Invoice balance {currency.format(session.invoiceBalanceMinor / 100)}</strong>
                    )}
                    {session.unbilledSubtotalMinor > 0 && (
                      <span>Unbilled subtotal {currency.format(session.unbilledSubtotalMinor / 100)} · before tax</span>
                    )}
                  </div>
                  <div className="billing-collection-actions">
                    {session.unbilledSubtotalMinor > 0 && (
                      <button className="solid-button compact" onClick={() => prepareSessionBill(session.id)} type="button">
                        Generate bill
                      </button>
                    )}
                    {session.invoiceBalanceMinor > 0 && (
                      <button className="plain-button" onClick={focusOpenInvoices} type="button">
                        Record payment
                      </button>
                    )}
                  </div>
                </div>
              ))}
            </div>
          )}
        </article>
      )}

      {canManageBilling && profile && (
        <article className="phase-card">
          <div className="card-heading">
            <div><h2>Restaurant billing profile</h2><p>Invoice identity and financial-year sequence settings.</p></div>
            <span className="count-pill">{registrationLabels[profile.registration_type]}</span>
          </div>
          <form className="billing-profile-form" onSubmit={saveProfile}>
            <label>Legal name<input maxLength={120} onChange={(event) => setLegalName(event.target.value)} required value={legalName} /></label>
            <label>Trade name<input maxLength={120} onChange={(event) => setTradeName(event.target.value)} value={tradeName} /></label>
            <label>GST registration
              <select onChange={(event) => setRegistrationType(event.target.value as BillingProfile['registration_type'])} value={registrationType}>
                <option value="unregistered">Unregistered</option>
                <option value="regular">Regular</option>
                <option value="composition">Composition</option>
              </select>
            </label>
            <label>GSTIN<input maxLength={15} onChange={(event) => setGstin(event.target.value.toUpperCase())} value={gstin} /></label>
            <label>State code<input inputMode="numeric" maxLength={2} onChange={(event) => setStateCode(event.target.value)} value={stateCode} /></label>
            <label>Invoice prefix<input maxLength={12} onChange={(event) => setInvoicePrefix(event.target.value)} required value={invoicePrefix} /></label>
            <label>Financial year starts in month<input max="12" min="1" onChange={(event) => setFinancialYearStartMonth(event.target.value)} required type="number" value={financialYearStartMonth} /></label>
            <label>Timezone<input onChange={(event) => setTimezone(event.target.value)} required value={timezone} /></label>
            <label className="billing-address-field">Business address<textarea maxLength={300} onChange={(event) => setBusinessAddress(event.target.value)} required value={businessAddress} /></label>
            <button className="solid-button compact" disabled={busyAction === 'save-profile'} type="submit">
              {busyAction === 'save-profile' ? 'Saving…' : 'Save billing profile'}
            </button>
          </form>
        </article>
      )}

      {canManageBilling && (
        <article className="phase-card">
          <div className="card-heading">
            <div><h2>Item tax rates</h2><p>Rates are effective-dated and copied to each issued invoice. Confirm rates and HSN/SAC codes with your accountant.</p></div>
          </div>
          <form className="billing-tax-form" onSubmit={saveTaxRate}>
            <label>Menu item
              <select onChange={(event) => setTaxMenuItemId(event.target.value)} required value={taxMenuItemId}>
                {menuItems.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
              </select>
            </label>
            <label>GST rate (%)<input max="100" min="0" onChange={(event) => setTaxRatePercent(event.target.value)} required step="0.01" type="number" value={taxRatePercent} /></label>
            <label>HSN/SAC code<input maxLength={16} onChange={(event) => setHsnSacCode(event.target.value)} required={registrationType === 'regular'} value={hsnSacCode} /></label>
            <label>Effective from<input onChange={(event) => setTaxEffectiveFrom(event.target.value)} required type="date" value={taxEffectiveFrom} /></label>
            <label className="billing-check-field"><input checked={taxInclusive} onChange={(event) => setTaxInclusive(event.target.checked)} type="checkbox" /> Menu price includes tax</label>
            <button className="solid-button compact" disabled={busyAction === 'save-tax' || menuItems.length === 0} type="submit">
              {busyAction === 'save-tax' ? 'Saving…' : 'Add effective rate'}
            </button>
          </form>
          {menuItems.length === 0 ? <p className="empty-copy">Add menu items before configuring tax rates.</p> : (
            <div className="billing-tax-list">
              {menuItems.map((item) => {
                const current = activeTaxRate(item.id)
                return (
                  <div className="billing-tax-row" key={item.id}>
                    <strong>{item.name}</strong>
                    <span>{current ? `${(current.tax_rate_bps / 100).toFixed(2)}%${current.price_includes_tax ? ' inclusive' : ' exclusive'}` : 'No current rate set'}</span>
                    <small>{current?.hsn_sac_code ?? 'HSN/SAC not set'}</small>
                  </div>
                )
              })}
            </div>
          )}
        </article>
      )}

      <div className="billing-columns">
        <article className="phase-card billing-create-card" id="billing-create-card">
          <div className="card-heading">
            <div><h2>Issue a bill</h2><p>Select unbilled quantities from one table session or counter order.</p></div>
          </div>
          {!canIssueBill ? <p className="empty-copy">Your role can view invoices but cannot issue bills.</p> : scopes.length === 0 ? (
            <p className="empty-copy">No active or served orders are ready for billing.</p>
          ) : (
            <form className="billing-create-form" onSubmit={createBill}>
              <label>Table session / order
                <select
                  onChange={(event) => {
                    setSelectedScopeKey(event.target.value)
                    setItemQuantities({})
                    setIssueKey('')
                  }}
                  value={selectedScopeKey}
                >
                  <option value="">Select a billing scope</option>
                  {scopes.map((scope) => <option key={scope.key} value={scope.key}>{scope.label}</option>)}
                </select>
              </label>
              {selectedScope && (
                <>
                  <div className="billing-item-list">
                    {visibleOrderItems.map((item) => {
                      const remaining = getRemainingQuantity(item)
                      const order = orders.find((entry) => entry.id === item.order_id)
                      return (
                        <div className="billing-item-row" key={item.id}>
                          <span><strong>{item.name_snapshot}</strong><small>Order #{order?.display_number} · remaining {remaining}</small></span>
                          <span>{currency.format(item.unit_price_minor / 100)}</span>
                          <label>Bill qty
                            <input
                              max={remaining}
                              min="0"
                              onChange={(event) => {
                                setItemQuantities((current) => ({ ...current, [item.id]: event.target.value }))
                                setIssueKey('')
                              }}
                              type="number"
                              value={itemQuantities[item.id] ?? String(remaining)}
                            />
                          </label>
                        </div>
                      )
                    })}
                    {visibleOrderItems.length === 0 && <p className="empty-copy">No items were found for this billing scope.</p>}
                  </div>

                  <label>Split method
                    <select onChange={(event) => {
                      setSplitType(event.target.value as typeof splitType)
                      setIssueKey('')
                    }} value={splitType}>
                      <option value="none">Single bill</option>
                      <option value="items">By selected items / quantities</option>
                      <option value="equal">Equal shares</option>
                    </select>
                  </label>
                  {splitType === 'items' && <p className="billing-help">Issue this selection as one check, then issue another check for the remaining items or quantities.</p>}
                  {splitType === 'equal' && (
                    <label>Number of equal shares
                      <input max="20" min="2" onChange={(event) => {
                        setSplitCount(event.target.value)
                        setIssueKey('')
                      }} required type="number" value={splitCount} />
                    </label>
                  )}

                  <div className="billing-customer-grid">
                    <label>Customer name (optional)<input maxLength={120} onChange={(event) => {
                      setCustomerName(event.target.value)
                      setIssueKey('')
                    }} value={customerName} /></label>
                    <label>Phone (optional)<input maxLength={20} onChange={(event) => {
                      setCustomerPhone(event.target.value)
                      setIssueKey('')
                    }} value={customerPhone} /></label>
                    <label>Customer GSTIN (optional)<input maxLength={15} onChange={(event) => {
                      setCustomerGstin(event.target.value.toUpperCase())
                      setIssueKey('')
                    }} value={customerGstin} /></label>
                    <label>Place-of-supply state code (defaults to seller state)<input inputMode="numeric" maxLength={2} onChange={(event) => {
                      setCustomerStateCode(event.target.value)
                      setIssueKey('')
                    }} value={customerStateCode} /></label>
                  </div>
                  <button className="solid-button full-width" disabled={busyAction === 'create-bill' || !allocationsValid || selectedAllocations.length === 0} type="submit">
                    {busyAction === 'create-bill' ? 'Issuing…' : 'Issue invoice'}
                  </button>
                </>
              )}
            </form>
          )}
        </article>

        <article className="phase-card billing-list-card" id="billing-invoice-list">
          <div className="card-heading">
            <div><h2>Invoices</h2><p>Partial payments keep an invoice open with its remaining balance due.</p></div>
            <span className="count-pill">{bills.length}</span>
          </div>
          {bills.length === 0 ? <p className="empty-copy">No invoices have been issued.</p> : (
            <div className="billing-invoice-list">
              {bills.map((bill) => {
                const paid = getBillPaidAmount(bill.id)
                const balance = Math.max(0, bill.total_minor - paid)
                return (
                  <article className={`billing-invoice-card ${bill.status} ${printingBillId === bill.id ? 'print-target' : ''}`} key={bill.id}>
                    <div className="billing-invoice-heading">
                      <span><strong>{bill.invoice_number}</strong><small>{bill.invoice_date} · {bill.invoice_type.replace('_', ' ')}</small></span>
                      <span className={`table-state ${bill.status === 'paid' ? 'served' : bill.status === 'void' ? 'cleaning' : 'bill_requested'}`}>
                        {bill.status}
                      </span>
                    </div>
                    <div className="billing-seller-details">
                      <strong>{bill.seller_trade_name || bill.seller_legal_name}</strong>
                      {bill.seller_trade_name && <small>{bill.seller_legal_name}</small>}
                      <small>{bill.seller_address}</small>
                      {bill.seller_gstin && <small>GSTIN {bill.seller_gstin}</small>}
                      {bill.customer_name && <small>Bill to {bill.customer_name}{bill.customer_phone ? ` · ${bill.customer_phone}` : ''}</small>}
                      {bill.customer_gstin && <small>Customer GSTIN {bill.customer_gstin}</small>}
                      {bill.place_of_supply_state_code && <small>Place of supply {bill.place_of_supply_state_code}</small>}
                    </div>
                    <div className="billing-invoice-totals">
                      <span>Subtotal {currency.format(bill.item_subtotal_minor / 100)}</span>
                      <span>CGST {currency.format(bill.cgst_minor / 100)}</span>
                      <span>SGST {currency.format(bill.sgst_minor / 100)}</span>
                      <span>IGST {currency.format(bill.igst_minor / 100)}</span>
                      <strong>Total {currency.format(bill.total_minor / 100)}</strong>
                      <span>Paid {currency.format(paid / 100)} · Due {currency.format(balance / 100)}</span>
                    </div>
                    {bill.split_type === 'equal' && (
                      <p className="billing-help">
                        Equal split · {bill.split_count} shares · first share {currency.format(getShareAmount(bill.total_minor, bill.split_count, 1) / 100)}
                      </p>
                    )}
                    <ul className="billing-invoice-items">
                      {billItems.filter((item) => item.bill_id === bill.id).map((item) => (
                        <li key={item.id}>
                          <span>{item.quantity} × {item.name_snapshot}</span>
                          <small>{currency.format(item.line_total_minor / 100)} · GST {(item.tax_rate_bps / 100).toFixed(2)}%</small>
                        </li>
                      ))}
                    </ul>
                    {payments.filter((payment) => payment.bill_id === bill.id).length > 0 && (
                      <div className="billing-payment-list">
                        {payments.filter((payment) => payment.bill_id === bill.id).map((payment) => (
                          <small key={payment.id}>
                            {payment.method.toUpperCase()}{payment.share_number ? ` · share ${payment.share_number}` : ''} · {currency.format(payment.amount_minor / 100)}
                          </small>
                        ))}
                      </div>
                    )}
                    <button className="plain-button billing-print-button" onClick={() => setPrintingBillId(bill.id)} type="button">
                      Print / save PDF
                    </button>
                    {bill.status === 'open' && canRecordPayment && (
                      <div className="billing-payment-form">
                        <label>Amount (₹)
                          <input
                            min="0.01"
                            onChange={(event) => updatePaymentDraft(bill, { amount: event.target.value })}
                            step="0.01"
                            type="number"
                            value={getPaymentDraft(bill).amount}
                          />
                        </label>
                        <label>Method
                          <select
                            onChange={(event) => updatePaymentDraft(bill, { method: event.target.value as PaymentDraft['method'] })}
                            value={getPaymentDraft(bill).method}
                          >
                            <option value="cash">Cash</option>
                            <option value="card">Card</option>
                            <option value="upi">UPI</option>
                          </select>
                        </label>
                        {bill.split_type === 'equal' && (
                          <label>Share
                            <select
                              onChange={(event) => updatePaymentDraft(bill, {
                                shareNumber: event.target.value,
                                amount: (
                                  getShareAmount(bill.total_minor, bill.split_count, Number(event.target.value)) / 100
                                ).toFixed(2),
                              })}
                              value={getPaymentDraft(bill).shareNumber}
                            >
                              {Array.from({ length: bill.split_count }, (_unused, index) => (
                                <option key={index + 1} value={index + 1}>Share {index + 1}</option>
                              ))}
                            </select>
                          </label>
                        )}
                        <label>Reference (optional)
                          <input maxLength={100} onChange={(event) => updatePaymentDraft(bill, { reference: event.target.value })} value={getPaymentDraft(bill).reference} />
                        </label>
                        <button
                          className="solid-button compact"
                          disabled={busyAction === `payment-${bill.id}`}
                          onClick={() => void recordPayment(bill)}
                          type="button"
                        >{busyAction === `payment-${bill.id}` ? 'Recording…' : 'Record payment'}</button>
                      </div>
                    )}
                    {bill.status === 'open' && canRecordPayment && bill.split_type !== 'equal' && (
                      <button
                        className="solid-button compact billing-complete-payment"
                        disabled={busyAction === `payment-${bill.id}` || balance <= 0}
                        onClick={() => void completePayment(bill)}
                        type="button"
                      >
                        {busyAction === `payment-${bill.id}` ? 'Recording…' : `Complete payment · ${currency.format(balance / 100)}`}
                      </button>
                    )}
                    {bill.status === 'open' && canManageBilling && (
                      <button className="plain-button billing-void-button" disabled={busyAction === `void-${bill.id}`} onClick={() => void voidBill(bill)} type="button">
                        Void unpaid invoice
                      </button>
                    )}
                  </article>
                )
              })}
            </div>
          )}
        </article>
      </div>
    </section>
  )
}

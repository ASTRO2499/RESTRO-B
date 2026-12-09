import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database, Json } from '../lib/database.types'

type GuestPhaseProps = {
  supabase: SupabaseClient<Database>
}

type GuestSession = {
  guestToken: string
  restaurantName: string
  tableLabel: string
  expiresAt: string
}

type GuestMenuOption = {
  id: string
  name: string
  priceDeltaMinor: number
}

type GuestModifierGroup = {
  id: string
  name: string
  minSelect: number
  maxSelect: number
  options: GuestMenuOption[]
}

type GuestMenuItem = {
  id: string
  name: string
  category: string
  priceMinor: number
  groups: GuestModifierGroup[]
}

type GuestOrderStatus = {
  submissionId: string
  status: string
  orderNumber: number | null
  kitchenStatus: string | null
}

type GuestTableStatus = {
  tableStatus: string
  guestCount: number
  orders: GuestOrderStatus[]
}

type ItemDraft = {
  quantity: string
  notes: string
  selectedByGroup: Record<string, string[]>
}

type CartLine = {
  key: string
  menuItem: GuestMenuItem
  quantity: number
  notes: string
  modifierOptionIds: string[]
}

const currency = new Intl.NumberFormat('en-IN', {
  style: 'currency',
  currency: 'INR',
})

function getGuestTokenFromUrl() {
  return new URLSearchParams(window.location.hash.slice(1)).get('token') ?? ''
}

function isJsonRecord(value: Json): value is { [key: string]: Json | undefined } {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function readGuestMenu(value: Json): GuestMenuItem[] | null {
  if (!Array.isArray(value)) return null

  const menu: GuestMenuItem[] = []
  for (const entry of value) {
    if (!isJsonRecord(entry)) return null
    const { id, name, category, price_minor: priceMinor, groups } = entry
    if (
      typeof id !== 'string'
      || typeof name !== 'string'
      || typeof category !== 'string'
      || typeof priceMinor !== 'number'
      || !Array.isArray(groups)
    ) return null

    const parsedGroups: GuestModifierGroup[] = []
    for (const group of groups) {
      if (!isJsonRecord(group)) return null
      const { id: groupId, name: groupName, min_select: minSelect, max_select: maxSelect, options } = group
      if (
        typeof groupId !== 'string'
        || typeof groupName !== 'string'
        || typeof minSelect !== 'number'
        || typeof maxSelect !== 'number'
        || !Array.isArray(options)
      ) return null

      const parsedOptions: GuestMenuOption[] = []
      for (const option of options) {
        if (!isJsonRecord(option)) return null
        const { id: optionId, name: optionName, price_delta_minor: priceDeltaMinor } = option
        if (
          typeof optionId !== 'string'
          || typeof optionName !== 'string'
          || typeof priceDeltaMinor !== 'number'
        ) return null
        parsedOptions.push({ id: optionId, name: optionName, priceDeltaMinor })
      }

      parsedGroups.push({
        id: groupId,
        name: groupName,
        minSelect,
        maxSelect,
        options: parsedOptions,
      })
    }

    menu.push({ id, name, category, priceMinor, groups: parsedGroups })
  }
  return menu
}

function readStatus(value: Json): GuestTableStatus | null {
  if (!isJsonRecord(value)) return null
  const status = value.table_status
  const guestCount = value.guest_count
  const orders = value.orders
  if (typeof status !== 'string' || typeof guestCount !== 'number' || !Array.isArray(orders)) return null

  const parsedOrders: GuestOrderStatus[] = []
  for (const order of orders) {
    if (!isJsonRecord(order)) return null
    const submissionId = order.submission_id
    const submissionStatus = order.status
    const orderNumber = order.order_number
    const kitchenStatus = order.kitchen_status
    if (
      typeof submissionId !== 'string'
      || typeof submissionStatus !== 'string'
      || (typeof orderNumber !== 'number' && orderNumber !== null)
      || (typeof kitchenStatus !== 'string' && kitchenStatus !== null)
    ) return null
    parsedOrders.push({
      submissionId,
      status: submissionStatus,
      orderNumber,
      kitchenStatus,
    })
  }

  return { tableStatus: status, guestCount, orders: parsedOrders }
}

function readSubmissionResult(value: Json) {
  if (!isJsonRecord(value)) return null
  const status = value.status
  const orderId = value.order_id
  if (typeof status !== 'string' || (typeof orderId !== 'string' && orderId !== null)) return null
  return { status, orderId }
}

function createEmptyDraft(): ItemDraft {
  return { quantity: '1', notes: '', selectedByGroup: {} }
}

export function GuestPhase({ supabase }: GuestPhaseProps) {
  const [qrToken] = useState(getGuestTokenFromUrl)
  const [guestCount, setGuestCount] = useState('2')
  const [guestLabel, setGuestLabel] = useState('')
  const [guestPhone, setGuestPhone] = useState('')
  const [phoneConsent, setPhoneConsent] = useState(false)
  const [guestSession, setGuestSession] = useState<GuestSession | null>(null)
  const [tableStatus, setTableStatus] = useState<GuestTableStatus | null>(null)
  const [menuItems, setMenuItems] = useState<GuestMenuItem[]>([])
  const [menuLoading, setMenuLoading] = useState(false)
  const [menuError, setMenuError] = useState('')
  const [drafts, setDrafts] = useState<Record<string, ItemDraft>>({})
  const [cart, setCart] = useState<CartLine[]>([])
  const [idempotencyKey, setIdempotencyKey] = useState('')
  const [busy, setBusy] = useState(false)
  const [errorMessage, setErrorMessage] = useState('')
  const [notice, setNotice] = useState('')

  useEffect(() => {
    if (!guestSession) return
    const activeSession = guestSession

    let active = true
    async function refreshStatus() {
      try {
        const { data, error } = await supabase.rpc('get_guest_table_status', {
          p_guest_token: activeSession.guestToken,
        })
        if (!active) return
        if (error) {
          setErrorMessage(error.message)
        } else {
          const status = readStatus(data)
          if (status) {
            setTableStatus(status)
            setErrorMessage('')
          } else {
            setErrorMessage('Could not read the table session status.')
          }
        }
      } catch (error) {
        if (active) setErrorMessage(error instanceof Error ? error.message : 'Could not refresh the table session.')
      }
    }

    async function loadMenu() {
      setMenuLoading(true)
      setMenuError('')
      try {
        const { data, error } = await supabase.rpc('get_guest_menu', {
          p_guest_token: activeSession.guestToken,
        })
        if (!active) return
        if (error) {
          setMenuError(error.message)
        } else {
          const menu = readGuestMenu(data)
          if (menu) {
            setMenuItems(menu)
          } else {
            setMenuError('Could not read the restaurant menu.')
          }
        }
      } catch (error) {
        if (active) setMenuError(error instanceof Error ? error.message : 'Could not load the restaurant menu.')
      } finally {
        if (active) setMenuLoading(false)
      }
    }

    void refreshStatus()
    void loadMenu()
    const timer = window.setInterval(() => void refreshStatus(), 5000)
    return () => {
      active = false
      window.clearInterval(timer)
    }
  }, [guestSession, supabase])

  async function startSession(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const parsedGuestCount = Number(guestCount)
    if (!Number.isInteger(parsedGuestCount) || parsedGuestCount < 1 || parsedGuestCount > 30) {
      setErrorMessage('Guest count must be between 1 and 30.')
      return
    }

    setBusy(true)
    setErrorMessage('')
    setNotice('')
    try {
      const { data, error } = await supabase.rpc('open_guest_session', {
        p_qr_token: qrToken,
        p_guest_count: parsedGuestCount,
        p_guest_label: guestLabel.trim(),
        p_guest_phone: phoneConsent ? guestPhone.trim() || null : null,
        p_phone_consent: phoneConsent,
      })
      if (error) throw error
      const opened = data[0]
      if (!opened) throw new Error('The guest session was not created.')

      setGuestSession({
        guestToken: opened.guest_token,
        restaurantName: opened.restaurant_name,
        tableLabel: opened.table_label,
        expiresAt: opened.expires_at,
      })
      window.history.replaceState(null, '', window.location.pathname)
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not open this table session.')
    } finally {
      setBusy(false)
    }
  }

  function changeModifier(item: GuestMenuItem, group: GuestModifierGroup, optionId: string, checked: boolean) {
    const currentDraft = drafts[item.id] ?? createEmptyDraft()
    const selected = currentDraft.selectedByGroup[group.id] ?? []
    if (checked && selected.length >= group.maxSelect) {
      setErrorMessage(`Choose no more than ${group.maxSelect} option${group.maxSelect === 1 ? '' : 's'} for ${group.name}.`)
      return
    }
    const nextSelected = checked
      ? [...selected, optionId]
      : selected.filter((id) => id !== optionId)
    setDrafts((current) => ({
      ...current,
      [item.id]: {
        ...(current[item.id] ?? createEmptyDraft()),
        selectedByGroup: { ...currentDraft.selectedByGroup, [group.id]: nextSelected },
      },
    }))
    setErrorMessage('')
  }

  function addToCart(item: GuestMenuItem) {
    const draft = drafts[item.id] ?? createEmptyDraft()
    const quantity = Number(draft.quantity)
    if (!Number.isInteger(quantity) || quantity < 1 || quantity > 99) {
      setErrorMessage('Each menu item quantity must be between 1 and 99.')
      return
    }

    const missingGroup = item.groups.find((group) => {
      const count = draft.selectedByGroup[group.id]?.length ?? 0
      return count < group.minSelect || count > group.maxSelect
    })
    if (missingGroup) {
      setErrorMessage(`Choose between ${missingGroup.minSelect} and ${missingGroup.maxSelect} options for ${missingGroup.name}.`)
      return
    }

    setCart((current) => [...current, {
      key: crypto.randomUUID(),
      menuItem: item,
      quantity,
      notes: draft.notes.trim(),
      modifierOptionIds: Object.values(draft.selectedByGroup).flat(),
    }])
    setIdempotencyKey('')
    setDrafts((current) => ({ ...current, [item.id]: createEmptyDraft() }))
    setErrorMessage('')
    setNotice(`${item.name} added to your order.`)
  }

  function removeCartLine(lineKey: string) {
    setCart((current) => current.filter((line) => line.key !== lineKey))
    setIdempotencyKey('')
  }

  function updateCartQuantity(lineKey: string, rawValue: string) {
    const quantity = Number(rawValue)
    if (!Number.isInteger(quantity) || quantity < 1 || quantity > 99) return
    setCart((current) => current.map((line) => (
      line.key === lineKey ? { ...line, quantity } : line
    )))
    setIdempotencyKey('')
  }

  function getLineTotal(line: CartLine) {
    const optionIds = new Set(line.modifierOptionIds)
    const modifierTotal = line.menuItem.groups
      .flatMap((group) => group.options)
      .filter((option) => optionIds.has(option.id))
      .reduce((total, option) => total + option.priceDeltaMinor, 0)
    return (line.menuItem.priceMinor + modifierTotal) * line.quantity
  }

  async function submitOrder() {
    if (!guestSession || cart.length === 0) return
    const key = idempotencyKey || crypto.randomUUID()
    setIdempotencyKey(key)
    setBusy(true)
    setErrorMessage('')
    setNotice('')
    try {
      const { data, error } = await supabase.rpc('create_guest_order', {
        p_guest_token: guestSession.guestToken,
        p_idempotency_key: key,
        p_items: cart.map((line) => ({
          menu_item_id: line.menuItem.id,
          quantity: line.quantity,
          notes: line.notes,
          modifier_option_ids: line.modifierOptionIds,
        })),
      })
      if (error) throw error
      const result = readSubmissionResult(data)
      if (!result) throw new Error('The restaurant did not return an order status.')
      setCart([])
      setIdempotencyKey('')
      setNotice(result.status === 'pending_approval'
        ? 'Your order was sent to staff for approval.'
        : 'Your order was sent to the kitchen.')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not submit your order.')
    } finally {
      setBusy(false)
    }
  }

  async function requestService(requestType: 'waiter' | 'water' | 'bill') {
    if (!guestSession) return
    setBusy(true)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('create_guest_service_request', {
        p_guest_token: guestSession.guestToken,
        p_request_type: requestType,
      })
      if (error) throw error
      const label = requestType === 'waiter' ? 'Waiter' : requestType === 'water' ? 'Water' : 'Bill'
      setNotice(`${label} request sent to restaurant staff.`)
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not send your request.')
    } finally {
      setBusy(false)
    }
  }

  const cartTotal = cart.reduce((total, line) => total + getLineTotal(line), 0)
  const categories = [...new Set(menuItems.map((item) => item.category))]

  return (
    <main className="guest-screen">
      <section className={`guest-card${guestSession ? ' has-session' : ''}`}>
        <div className="gate-brand"><span className="brand-mark">R</span><strong>restoflow<span>.</span></strong></div>
        {!guestSession ? (
          <>
            <p className="gate-eyebrow">TABLE QR</p>
            <h1>Start your table session</h1>
            <p className="gate-description">Enter your party size to open a session. Your phone number is optional and is only sent with your consent.</p>
            {!qrToken && <p className="phase-message error" role="alert">This QR link is missing its table token. Ask staff for a current QR code.</p>}
            <form className="guest-form" onSubmit={startSession}>
              <label>Number of guests
                <input max="30" min="1" onChange={(event) => setGuestCount(event.target.value)} required type="number" value={guestCount} />
              </label>
              <label>Name (optional)
                <input maxLength={60} onChange={(event) => setGuestLabel(event.target.value)} value={guestLabel} />
              </label>
              <label>Phone (optional)
                <input autoComplete="tel" maxLength={20} onChange={(event) => setGuestPhone(event.target.value)} type="tel" value={guestPhone} />
              </label>
              <label className="guest-consent">
                <input checked={phoneConsent} onChange={(event) => setPhoneConsent(event.target.checked)} type="checkbox" />
                <span>I consent to sharing this phone number with the restaurant.</span>
              </label>
              {errorMessage && <p className="phase-message error" role="alert">{errorMessage}</p>}
              <button className="solid-button full-width" disabled={busy || !qrToken} type="submit">
                {busy ? 'Opening table…' : 'Open table session'}
              </button>
            </form>
          </>
        ) : (
          <>
            <p className="gate-eyebrow">{guestSession.restaurantName}</p>
            <h1>{guestSession.tableLabel}</h1>
            <p className="gate-description">
              Session open for {tableStatus?.guestCount ?? guestCount} guests · Status: {tableStatus?.tableStatus.replace('_', ' ') ?? 'checking…'}
            </p>
            {errorMessage && <p className="phase-message error" role="alert">{errorMessage}</p>}
            {notice && <p className="phase-message success" role="status">{notice}</p>}

            <div className="guest-order-status-list">
              <h2>Your orders</h2>
              {tableStatus?.orders.length ? tableStatus.orders.map((order) => (
                <div className="guest-order-status" key={order.submissionId}>
                  <span>
                    <strong>{order.orderNumber ? `Order #${order.orderNumber}` : 'QR order'}</strong>
                    <small>{order.status === 'pending_approval'
                      ? 'Waiting for staff approval'
                      : order.status === 'rejected'
                        ? 'Declined by restaurant staff'
                        : 'Approved and sent to kitchen'}</small>
                  </span>
                  {order.status === 'accepted' && <span>{order.kitchenStatus ?? 'received'}</span>}
                </div>
              )) : <p>No QR orders yet.</p>}
            </div>

            <section className="guest-menu">
              <div className="card-heading">
                <div><h2>Menu</h2><p>Choose items and options, then send your order.</p></div>
              </div>
              {menuLoading ? <p className="empty-copy">Loading menu…</p> : menuError ? (
                <p className="phase-message error" role="alert">{menuError}</p>
              ) : menuItems.length === 0 ? (
                <p className="empty-copy">No menu items are currently available for QR ordering. Please call a waiter.</p>
              ) : categories.map((category) => (
                <div className="guest-menu-section" key={category}>
                  <h2>{category}</h2>
                  {menuItems.filter((item) => item.category === category).map((item) => {
                    const draft = drafts[item.id] ?? createEmptyDraft()
                    return (
                      <article className="guest-menu-item" key={item.id}>
                        <div className="guest-menu-item-heading">
                          <strong>{item.name}</strong>
                          <small>{currency.format(item.priceMinor / 100)}</small>
                        </div>
                        {item.groups.map((group) => (
                          <fieldset className="guest-modifier-group" key={group.id}>
                            <legend>{group.name} · choose {group.minSelect}–{group.maxSelect}</legend>
                            {group.options.map((option) => (
                              <label className="guest-modifier-option" key={option.id}>
                                <input
                                  checked={(draft.selectedByGroup[group.id] ?? []).includes(option.id)}
                                  onChange={(event) => changeModifier(item, group, option.id, event.target.checked)}
                                  type="checkbox"
                                />
                                <span>{option.name}{option.priceDeltaMinor > 0 ? ` (+${currency.format(option.priceDeltaMinor / 100)})` : ''}</span>
                              </label>
                            ))}
                          </fieldset>
                        ))}
                        <div className="guest-item-controls">
                          <label>Qty
                            <input max="99" min="1" onChange={(event) => setDrafts((current) => ({
                              ...current,
                              [item.id]: { ...draft, quantity: event.target.value },
                            }))} type="number" value={draft.quantity} />
                          </label>
                          <label>Note (optional)
                            <input
                              className="guest-notes-input"
                              maxLength={300}
                              onChange={(event) => setDrafts((current) => ({
                                ...current,
                                [item.id]: { ...draft, notes: event.target.value },
                              }))}
                              value={draft.notes}
                            />
                          </label>
                          <button className="plain-button" onClick={() => addToCart(item)} type="button">Add</button>
                        </div>
                      </article>
                    )
                  })}
                </div>
              ))}
            </section>

            {cart.length > 0 && (
              <section className="guest-cart">
                <h2>Your order</h2>
                {cart.map((line) => (
                  <div className="guest-cart-line" key={line.key}>
                    <div className="guest-cart-line-heading">
                      <strong>{line.menuItem.name}</strong>
                      <small>{currency.format(getLineTotal(line) / 100)}</small>
                    </div>
                    {line.modifierOptionIds.length > 0 && (
                      <small>{line.menuItem.groups.flatMap((group) => group.options)
                        .filter((option) => line.modifierOptionIds.includes(option.id))
                        .map((option) => option.name).join(', ')}</small>
                    )}
                    {line.notes && <small>Note: {line.notes}</small>}
                    <div className="guest-cart-line-controls">
                      <label>Qty
                        <input
                          max="99"
                          min="1"
                          onChange={(event) => updateCartQuantity(line.key, event.target.value)}
                          type="number"
                          value={line.quantity}
                        />
                      </label>
                      <button className="plain-button" onClick={() => removeCartLine(line.key)} type="button">Remove</button>
                    </div>
                  </div>
                ))}
                <div className="guest-cart-total">
                  <span>Estimated total</span><strong>{currency.format(cartTotal / 100)}</strong>
                </div>
                <button className="solid-button full-width" disabled={busy} onClick={() => void submitOrder()} type="button">
                  {busy ? 'Sending order…' : 'Send order to restaurant'}
                </button>
              </section>
            )}

            <div className="guest-service-actions">
              <button className="solid-button" disabled={busy} onClick={() => void requestService('waiter')} type="button">Call waiter</button>
              <button className="plain-button" disabled={busy} onClick={() => void requestService('water')} type="button">Request water</button>
              <button className="plain-button" disabled={busy} onClick={() => void requestService('bill')} type="button">Request bill</button>
            </div>
            <small className="guest-session-expiry">Guest access expires {new Date(guestSession.expiresAt).toLocaleTimeString()}.</small>
          </>
        )}
      </section>
    </main>
  )
}

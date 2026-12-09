import { useCallback, useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { AssignableRestaurantRole, Database, RestaurantRole } from '../lib/database.types'

type OwnerPhaseProps = {
  supabase: SupabaseClient<Database>
  restaurantId: string
  role: RestaurantRole
}

type MenuItem = Database['public']['Tables']['menu_items']['Row']
type KitchenStation = Database['public']['Tables']['kitchen_stations']['Row']
type ModifierGroup = Database['public']['Tables']['menu_modifier_groups']['Row']
type ModifierOption = Database['public']['Tables']['menu_modifier_options']['Row']
type Order = Database['public']['Tables']['orders']['Row']
type KitchenTicket = Database['public']['Tables']['kitchen_tickets']['Row']
type StaffProfile = Database['public']['Tables']['restaurant_staff_profiles']['Row']
type OrderWithTickets = Order & { tickets: KitchenTicket[] }

const currency = new Intl.NumberFormat('en-IN', {
  style: 'currency',
  currency: 'INR',
  maximumFractionDigits: 2,
})

const statusLabels: Record<KitchenTicket['status'], string> = {
  queued: 'Queued',
  preparing: 'Preparing',
  ready: 'Ready to serve',
  partially_served: 'Partially served',
  served: 'Served',
  cancelled: 'Cancelled',
}

export function OwnerPhase({ supabase, restaurantId, role }: OwnerPhaseProps) {
  const [menuItems, setMenuItems] = useState<MenuItem[]>([])
  const [stations, setStations] = useState<KitchenStation[]>([])
  const [modifierGroups, setModifierGroups] = useState<ModifierGroup[]>([])
  const [modifierOptions, setModifierOptions] = useState<ModifierOption[]>([])
  const [orders, setOrders] = useState<OrderWithTickets[]>([])
  const [orderSubtotals, setOrderSubtotals] = useState<Record<string, number>>({})
  const [staffProfiles, setStaffProfiles] = useState<StaffProfile[]>([])
  const [quantities, setQuantities] = useState<Record<string, number>>({})
  const [itemNotes, setItemNotes] = useState<Record<string, string>>({})
  const [selectedModifiers, setSelectedModifiers] = useState<Record<string, string[]>>({})
  const [itemName, setItemName] = useState('')
  const [category, setCategory] = useState('General')
  const [price, setPrice] = useState('')
  const [stationId, setStationId] = useState('')
  const [prepMinutes, setPrepMinutes] = useState('15')
  const [newStationName, setNewStationName] = useState('')
  const [tableLabel, setTableLabel] = useState('Counter')
  const [waiterLabel, setWaiterLabel] = useState('')
  const [memberEmail, setMemberEmail] = useState('')
  const [memberRole, setMemberRole] = useState<AssignableRestaurantRole>('kitchen')
  const [waiterDisplayName, setWaiterDisplayName] = useState('')
  const [waiterPhone, setWaiterPhone] = useState('')
  const [loading, setLoading] = useState(true)
  const [savingItem, setSavingItem] = useState(false)
  const [savingStation, setSavingStation] = useState(false)
  const [creatingOrder, setCreatingOrder] = useState(false)
  const [savingMember, setSavingMember] = useState(false)
  const [busyTicketId, setBusyTicketId] = useState<string | null>(null)
  const [errorMessage, setErrorMessage] = useState('')
  const [notice, setNotice] = useState('')

  const loadData = useCallback(async () => {
    try {
      const [menuResult, stationResult, groupResult, optionResult, orderResult, profileResult] = await Promise.all([
        supabase
          .from('menu_items')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('name'),
        supabase
          .from('kitchen_stations')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .eq('is_active', true)
          .order('name'),
        supabase
          .from('menu_modifier_groups')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .eq('is_active', true)
          .order('sort_order'),
        supabase
          .from('menu_modifier_options')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .eq('is_available', true)
          .order('name'),
        supabase
          .from('orders')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('created_at', { ascending: false })
          .limit(20),
        supabase
          .from('restaurant_staff_profiles')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('display_name'),
      ])

      if (menuResult.error) throw menuResult.error
      if (stationResult.error) throw stationResult.error
      if (groupResult.error) throw groupResult.error
      if (optionResult.error) throw optionResult.error
      if (orderResult.error) throw orderResult.error
      if (profileResult.error) throw profileResult.error

      let tickets: KitchenTicket[] = []
      const orderSubtotalTotals: Record<string, number> = {}
      if (orderResult.data.length > 0) {
        const orderIds = orderResult.data.map((order) => order.id)
        const [ticketResult, itemResult] = await Promise.all([
          supabase
            .from('kitchen_tickets')
            .select('*')
            .eq('restaurant_id', restaurantId)
            .in('order_id', orderIds),
          supabase
            .from('order_items')
            .select('order_id, unit_price_minor, quantity')
            .eq('restaurant_id', restaurantId)
            .in('order_id', orderIds),
        ])
        if (ticketResult.error) throw ticketResult.error
        if (itemResult.error) throw itemResult.error
        tickets = ticketResult.data
        for (const item of itemResult.data) {
          orderSubtotalTotals[item.order_id] = (orderSubtotalTotals[item.order_id] ?? 0)
            + item.unit_price_minor * item.quantity
        }
      }

      const ticketsByOrder = new Map<string, KitchenTicket[]>()
      for (const ticket of tickets) {
        const orderTickets = ticketsByOrder.get(ticket.order_id) ?? []
        orderTickets.push(ticket)
        ticketsByOrder.set(ticket.order_id, orderTickets)
      }
      setErrorMessage('')
      setMenuItems(menuResult.data)
      setStations(stationResult.data)
      setModifierGroups(groupResult.data)
      setModifierOptions(optionResult.data)
      setOrders(orderResult.data.map((order) => ({ ...order, tickets: ticketsByOrder.get(order.id) ?? [] })))
      setOrderSubtotals(orderSubtotalTotals)
      setStaffProfiles(profileResult.data)
      setStationId((current) => current || stationResult.data[0]?.id || '')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not load the owner workspace.')
    } finally {
      setLoading(false)
    }
  }, [restaurantId, supabase])

  useEffect(() => {
    let active = true
    queueMicrotask(() => {
      if (active) void loadData()
    })
    const channel = supabase
      .channel(`owner-kitchen-${restaurantId}`)
      .on(
        'postgres_changes',
        {
          event: '*',
          schema: 'public',
          table: 'kitchen_tickets',
          filter: `restaurant_id=eq.${restaurantId}`,
        },
        () => void loadData(),
      )
      .on(
        'postgres_changes',
        {
          event: '*',
          schema: 'public',
          table: 'menu_items',
          filter: `restaurant_id=eq.${restaurantId}`,
        },
        () => void loadData(),
      )
      .subscribe()

    return () => {
      active = false
      void supabase.removeChannel(channel)
    }
  }, [loadData, restaurantId, supabase])

  async function addMenuItem(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setSavingItem(true)
    setErrorMessage('')
    setNotice('')

    const parsedPrice = Number(price)
    const priceMinor = Math.round(parsedPrice * 100)
    const parsedPrepSeconds = Number(prepMinutes) * 60
    if (!Number.isFinite(parsedPrice) || !Number.isSafeInteger(priceMinor) || priceMinor < 1 || priceMinor > 2147483647) {
      setErrorMessage('Enter a valid price greater than ₹0 and within the supported range.')
      setSavingItem(false)
      return
    }
    if (!stationId || !Number.isInteger(parsedPrepSeconds) || parsedPrepSeconds < 30 || parsedPrepSeconds > 7200) {
      setErrorMessage('Choose a kitchen station and prep time between 1 and 120 minutes.')
      setSavingItem(false)
      return
    }

    try {
      const { data, error } = await supabase
        .from('menu_items')
        .insert({
          restaurant_id: restaurantId,
          name: itemName.trim(),
          category: category.trim() || 'General',
          station_id: stationId,
          target_prep_seconds: parsedPrepSeconds,
          price_minor: priceMinor,
        })
        .select('*')
        .single()

      if (error) throw error
      setMenuItems((current) => [...current, data].sort((a, b) => a.name.localeCompare(b.name)))
      setItemName('')
      setCategory('General')
      setPrice('')
      setNotice('Menu item added.')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not add the menu item.')
    } finally {
      setSavingItem(false)
    }
  }

  async function addStation(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setSavingStation(true)
    setErrorMessage('')
    setNotice('')

    try {
      const { data, error } = await supabase
        .from('kitchen_stations')
        .insert({ restaurant_id: restaurantId, name: newStationName.trim() })
        .select('*')
        .single()

      if (error) throw error
      setStations((current) => [...current, data].sort((a, b) => a.name.localeCompare(b.name)))
      setStationId((current) => current || data.id)
      setNewStationName('')
      setNotice('Kitchen station added.')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not add the kitchen station.')
    } finally {
      setSavingStation(false)
    }
  }

  async function toggleAvailability(item: MenuItem) {
    setErrorMessage('')
    setNotice('')

    try {
      const { error } = await supabase
        .from('menu_items')
        .update({ is_available: !item.is_available, updated_at: new Date().toISOString() })
        .eq('restaurant_id', restaurantId)
        .eq('id', item.id)

      if (error) throw error

      setMenuItems((current) => current.map((entry) => (
        entry.id === item.id ? { ...entry, is_available: !entry.is_available } : entry
      )))
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not change menu availability.')
    }
  }

  async function createOrder(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setCreatingOrder(true)
    setErrorMessage('')
    setNotice('')

    const items = Object.entries(quantities)
      .filter(([, quantity]) => quantity > 0)
      .map(([menu_item_id, quantity]) => ({
        menu_item_id,
        quantity,
        notes: itemNotes[menu_item_id]?.trim() ?? '',
        modifier_option_ids: selectedModifiers[menu_item_id] ?? [],
      }))

    if (items.length === 0 || items.some((item) => item.quantity > 99)) {
      setErrorMessage('Choose at least one available menu item and keep each quantity between 1 and 99.')
      setCreatingOrder(false)
      return
    }
    if (items.some((item) => {
      const selected = selectedModifiers[item.menu_item_id] ?? []
      return modifierGroups.some((group) => {
        if (group.menu_item_id !== item.menu_item_id) return false
        const selectedCount = selected.filter((id) => modifierOptions.some((option) => (
          option.id === id && option.group_id === group.id
        ))).length
        return selectedCount < group.min_select || selectedCount > group.max_select
      })
    })) {
      setErrorMessage('Check the required and maximum modifier choices for each selected item.')
      setCreatingOrder(false)
      return
    }

    try {
      const { error } = await supabase.rpc('create_order', {
        p_restaurant_id: restaurantId,
        p_items: items,
        p_source: 'owner',
        p_table_label: tableLabel.trim(),
        p_waiter_label: waiterLabel.trim(),
      })

      if (error) throw error
      setQuantities({})
      setItemNotes({})
      setSelectedModifiers({})
      setNotice('Order sent to the kitchen. The new ticket will appear on the kitchen display.')
      await loadData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not send the order to the kitchen.')
    } finally {
      setCreatingOrder(false)
    }
  }

  async function addTeamMember(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setSavingMember(true)
    setErrorMessage('')
    setNotice('')

    try {
      const { error } = memberRole === 'waiter'
        ? await supabase.rpc('add_waiter_member', {
          p_restaurant_id: restaurantId,
          p_email: memberEmail.trim(),
          p_display_name: waiterDisplayName.trim(),
          p_phone: waiterPhone.trim() || null,
        })
        : await supabase.rpc('add_existing_member', {
          p_restaurant_id: restaurantId,
          p_email: memberEmail.trim(),
          p_role: memberRole,
        })

      if (error) throw error
      setMemberEmail('')
      setWaiterDisplayName('')
      setWaiterPhone('')
      setNotice(memberRole === 'waiter'
        ? 'Waiter profile saved and linked to the account.'
        : 'Team member added. They can now sign in to their assigned workspace.')
      await loadData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not add the team member.')
    } finally {
      setSavingMember(false)
    }
  }

  async function markServed(ticketId: string) {
    setBusyTicketId(ticketId)
    setErrorMessage('')
    setNotice('')

    try {
      const { error } = await supabase.rpc('serve_kitchen_items', {
        p_ticket_id: ticketId,
      })

      if (error) throw error
      setNotice('Order marked as served.')
      await loadData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not mark the order as served.')
    } finally {
      setBusyTicketId(null)
    }
  }

  const canManageTeam = role === 'owner' || role === 'admin'
  const canManageMenu = role === 'owner' || role === 'admin' || role === 'manager'
  const availableItems = menuItems.filter((item) => item.is_available)
  const selectedTotal = availableItems.reduce(
    (total, item) => {
      const modifierDelta = (selectedModifiers[item.id] ?? []).reduce((sum, optionId) => (
        sum + (modifierOptions.find((option) => option.id === optionId)?.price_delta_minor ?? 0)
      ), 0)
      return total + (item.price_minor + modifierDelta) * (quantities[item.id] ?? 0)
    },
    0,
  )

  return (
    <section className="phase-page">
      <div className="phase-heading">
        <div>
          <p className="section-eyebrow">OWNER PHASE</p>
          <h1>Restaurant operations</h1>
          <p>Manage the menu, send orders, and follow each order through the kitchen.</p>
        </div>
        <span className="live-indicator"><i /> Supabase workspace</span>
      </div>

      {errorMessage && <p className="phase-message error" role="alert">{errorMessage}</p>}
      {notice && <p className="phase-message success" role="status">{notice}</p>}

      <div className="owner-columns">
        <div className="owner-main-column">
          <article className="phase-card">
            <div className="card-heading">
              <div><h2>Menu</h2><p>Items here are used to create kitchen orders.</p></div>
              <span className="count-pill">{menuItems.length}</span>
            </div>

            <form className="inline-form menu-create-form" onSubmit={addMenuItem}>
              <label>Item name<input maxLength={120} onChange={(event) => setItemName(event.target.value)} required value={itemName} /></label>
              <label>Category<input maxLength={80} onChange={(event) => setCategory(event.target.value)} value={category} /></label>
              <label>Price (₹)<input min="0.01" onChange={(event) => setPrice(event.target.value)} required step="0.01" type="number" value={price} /></label>
              <label>Kitchen station
                <select onChange={(event) => setStationId(event.target.value)} required value={stationId}>
                  {stations.length === 0 && <option value="">Add a station first</option>}
                  {stations.map((station) => <option key={station.id} value={station.id}>{station.name}</option>)}
                </select>
              </label>
              <label>Prep target (minutes)
                <input max="120" min="1" onChange={(event) => setPrepMinutes(event.target.value)} required type="number" value={prepMinutes} />
              </label>
              <button className="solid-button compact" disabled={savingItem || stations.length === 0} type="submit">{savingItem ? 'Adding…' : 'Add item'}</button>
            </form>

            {canManageMenu && (
              <form className="inline-form station-create-form" onSubmit={addStation}>
                <label>New kitchen station<input maxLength={60} onChange={(event) => setNewStationName(event.target.value)} required value={newStationName} /></label>
                <button className="plain-button" disabled={savingStation} type="submit">{savingStation ? 'Adding…' : 'Add station'}</button>
              </form>
            )}

            {loading ? <p className="empty-copy">Loading menu…</p> : menuItems.length === 0 ? (
              <p className="empty-copy">Add the first menu item to begin sending orders to the kitchen.</p>
            ) : (
              <div className="menu-list">
                {menuItems.map((item) => (
                  <div key={item.id}>
                    <div className="menu-row">
                      <span className="menu-item-copy"><strong>{item.name}</strong><small>{item.category}</small></span>
                      <strong className="menu-price">{currency.format(item.price_minor / 100)}</strong>
                      <button
                        className={`availability-button${item.is_available ? ' available' : ''}`}
                        onClick={() => void toggleAvailability(item)}
                        type="button"
                      >
                        {item.is_available ? 'Available' : 'Unavailable'}
                      </button>
                    </div>
                    {canManageMenu && (
                      <>
                        <MenuRouting
                          item={item}
                          onUpdated={(updatedItem) => setMenuItems((current) => current.map((entry) => (
                            entry.id === updatedItem.id ? updatedItem : entry
                          )))}
                          stations={stations}
                          supabase={supabase}
                        />
                        <MenuModifiers
                          groups={modifierGroups.filter((group) => group.menu_item_id === item.id)}
                          itemId={item.id}
                          onGroupCreated={(group) => setModifierGroups((current) => [...current, group])}
                          onOptionCreated={(option) => setModifierOptions((current) => [...current, option])}
                          options={modifierOptions}
                          restaurantId={restaurantId}
                          supabase={supabase}
                        />
                      </>
                    )}
                  </div>
                ))}
              </div>
            )}
          </article>

          <article className="phase-card">
            <div className="card-heading">
              <div><h2>Recent orders</h2><p>Kitchen updates appear here in real time.</p></div>
              <button className="plain-button" onClick={() => void loadData()} type="button">Refresh</button>
            </div>
            {loading ? <p className="empty-copy">Loading orders…</p> : orders.length === 0 ? (
              <p className="empty-copy">No orders yet. Create one from the order panel.</p>
            ) : (
              <div className="order-list-connected">
                {orders.map((order) => {
                  const readyTickets = order.tickets.filter((ticket) => ticket.status === 'ready' || ticket.status === 'partially_served')
                  return (
                    <div className="connected-order-row" key={order.id}>
                      <span className="order-number">#{String(order.display_number).padStart(3, '0')}</span>
                      <span className="order-created">{new Date(order.created_at).toLocaleTimeString('en-IN', { hour: 'numeric', minute: '2-digit' })}</span>
                      <span className="order-location">
                        {order.table_label}
                        {order.waiter_label ? ` · Taken by ${order.waiter_label}` : ` · ${order.source.toUpperCase()} order`}
                      </span>
                      <strong className="order-subtotal">Subtotal {currency.format((orderSubtotals[order.id] ?? 0) / 100)}</strong>
                      <span className={`ticket-status ${order.tickets[0]?.status ?? 'queued'}`}>
                        {order.tickets.length
                          ? order.tickets.map((ticket) => `${stations.find((station) => station.id === ticket.station_id)?.name ?? 'Station'}: ${statusLabels[ticket.status]}`).join(' · ')
                          : 'Ticket pending'}
                      </span>
                      {readyTickets.map((ticket) => (
                        <button
                          className="plain-button"
                          disabled={busyTicketId === ticket.id}
                          onClick={() => void markServed(ticket.id)}
                          type="button"
                          key={ticket.id}
                        >
                          {busyTicketId === ticket.id ? 'Saving…' : `Serve ${stations.find((station) => station.id === ticket.station_id)?.name ?? 'ticket'}`}
                        </button>
                      ))}
                    </div>
                  )
                })}
              </div>
            )}
          </article>

          {canManageTeam && (
            <article className="phase-card">
              <div className="card-heading">
                <div><h2>Connect restaurant staff</h2><p>Staff must create and confirm their RestoFlow account first. Waiters also get a named staff profile.</p></div>
              </div>
              <form className="inline-form member-form" onSubmit={addTeamMember}>
                <label>Team member email<input autoComplete="email" onChange={(event) => setMemberEmail(event.target.value)} required type="email" value={memberEmail} /></label>
                <label>Role
                  <select
                    onChange={(event) => {
                      const selectedRole = event.target.value
                      if (selectedRole === 'kitchen' || selectedRole === 'waiter' || selectedRole === 'cashier') {
                        setMemberRole(selectedRole)
                      }
                    }}
                    value={memberRole}
                  >
                    <option value="kitchen">Kitchen</option>
                    <option value="waiter">Waiter</option>
                    <option value="cashier">Cashier</option>
                  </select>
                </label>
                {memberRole === 'waiter' && (
                  <>
                    <label>Waiter display name<input maxLength={80} onChange={(event) => setWaiterDisplayName(event.target.value)} required value={waiterDisplayName} /></label>
                    <label>Phone (optional)<input autoComplete="tel" maxLength={20} onChange={(event) => setWaiterPhone(event.target.value)} value={waiterPhone} /></label>
                  </>
                )}
                <button className="solid-button compact" disabled={savingMember} type="submit">{savingMember ? 'Adding…' : 'Add team member'}</button>
              </form>
              <div className="staff-profile-list">
                <strong>Waiter profiles</strong>
                {staffProfiles.length === 0 ? <p className="empty-copy">No waiter profiles have been added.</p> : (
                  staffProfiles.map((profile) => (
                    <div className="staff-profile-row" key={profile.user_id}>
                      <span>{profile.display_name}</span>
                      <small>{profile.phone ?? 'Phone not provided'}</small>
                    </div>
                  ))
                )}
              </div>
            </article>
          )}
        </div>

        <aside className="owner-side-column">
          <article className="phase-card order-builder">
            <div className="card-heading">
              <div><h2>Send an order</h2><p>Submitting creates a kitchen ticket atomically.</p></div>
            </div>
            {availableItems.length === 0 ? (
              <p className="empty-copy">Add an available menu item before creating an order.</p>
            ) : (
              <form onSubmit={createOrder}>
                <label className="order-context-field">Table / service label
                  <input maxLength={40} onChange={(event) => setTableLabel(event.target.value)} required value={tableLabel} />
                </label>
                <label className="order-context-field">Waiter label
                  <input maxLength={80} onChange={(event) => setWaiterLabel(event.target.value)} value={waiterLabel} />
                </label>
                <div className="order-item-picker">
                  {availableItems.map((item) => (
                    <div className="picker-item" key={item.id}>
                      <label className="picker-row">
                        <span><strong>{item.name}</strong><small>{currency.format(item.price_minor / 100)}</small></span>
                        <input
                          aria-label={`Quantity of ${item.name}`}
                          max={99}
                          min={0}
                          onChange={(event) => setQuantities((current) => ({
                            ...current,
                            [item.id]: Number(event.target.value),
                          }))}
                          type="number"
                          value={quantities[item.id] ?? 0}
                        />
                      </label>
                      <input
                        aria-label={`Kitchen note for ${item.name}`}
                        className="item-note-input"
                        maxLength={300}
                        onChange={(event) => setItemNotes((current) => ({ ...current, [item.id]: event.target.value }))}
                        placeholder="Kitchen note (optional)"
                        value={itemNotes[item.id] ?? ''}
                      />
                      {modifierGroups
                        .filter((group) => group.menu_item_id === item.id)
                        .map((group) => {
                          const options = modifierOptions.filter((option) => option.group_id === group.id)
                          const selected = selectedModifiers[item.id] ?? []
                          return (
                            <fieldset className="modifier-picker" key={group.id}>
                              <legend>{group.name}{group.min_select > 0 ? ` · choose ${group.min_select}–${group.max_select}` : ` · choose up to ${group.max_select}`}</legend>
                              {options.map((option) => (
                                <label key={option.id}>
                                  <input
                                    checked={selected.includes(option.id)}
                                    onChange={() => setSelectedModifiers((current) => {
                                      const currentSelected = current[item.id] ?? []
                                      const groupOptionIds = new Set(options.map((entry) => entry.id))
                                      const selectedInGroup = currentSelected.filter((id) => groupOptionIds.has(id))
                                      const selectedOutsideGroup = currentSelected.filter((id) => !groupOptionIds.has(id))
                                      const nextInGroup = selectedInGroup.includes(option.id)
                                        ? selectedInGroup.filter((id) => id !== option.id)
                                        : group.max_select === 1
                                          ? [option.id]
                                          : selectedInGroup.length < group.max_select
                                            ? [...selectedInGroup, option.id]
                                            : selectedInGroup
                                      return { ...current, [item.id]: [...selectedOutsideGroup, ...nextInGroup] }
                                    })}
                                    disabled={
                                      group.max_select > 1
                                      && !selected.includes(option.id)
                                      && selected.filter((id) => options.some((entry) => entry.id === id)).length >= group.max_select
                                    }
                                    type="checkbox"
                                    name={`modifier-${item.id}-${group.id}`}
                                  />
                                  <span>{option.name}{option.price_delta_minor > 0 ? ` (+${currency.format(option.price_delta_minor / 100)})` : ''}</span>
                                </label>
                              ))}
                            </fieldset>
                          )
                        })}
                    </div>
                  ))}
                </div>
                <div className="order-total"><span>Subtotal</span><strong>{currency.format(selectedTotal / 100)}</strong></div>
                <button className="solid-button full-width" disabled={creatingOrder || selectedTotal <= 0} type="submit">
                  {creatingOrder ? 'Sending to kitchen…' : 'Create order & kitchen ticket'}
                </button>
              </form>
            )}
          </article>

          <div className="connection-note">
            <strong>Owner → Kitchen connection</strong>
            <p>Menu prices are read from the database. Creating an order records item snapshots and its kitchen ticket in one transaction. Ticket status changes sync back to this page.</p>
          </div>
        </aside>
      </div>
    </section>
  )
}

type MenuModifiersProps = {
  groups: ModifierGroup[]
  itemId: string
  onGroupCreated: (group: ModifierGroup) => void
  onOptionCreated: (option: ModifierOption) => void
  options: ModifierOption[]
  restaurantId: string
  supabase: SupabaseClient<Database>
}

type MenuRoutingProps = {
  item: MenuItem
  onUpdated: (item: MenuItem) => void
  stations: KitchenStation[]
  supabase: SupabaseClient<Database>
}

function MenuRouting({ item, onUpdated, stations, supabase }: MenuRoutingProps) {
  const [stationId, setStationId] = useState(item.station_id)
  const [prepMinutes, setPrepMinutes] = useState(String(Math.ceil(item.target_prep_seconds / 60)))
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState('')

  async function saveRouting(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const targetPrepSeconds = Number(prepMinutes) * 60
    if (!stationId || !Number.isInteger(targetPrepSeconds) || targetPrepSeconds < 30 || targetPrepSeconds > 7200) {
      setMessage('Prep target must be between 1 and 120 minutes.')
      return
    }

    setSaving(true)
    setMessage('')
    try {
      const { data, error } = await supabase
        .from('menu_items')
        .update({
          station_id: stationId,
          target_prep_seconds: targetPrepSeconds,
          updated_at: new Date().toISOString(),
        })
        .eq('restaurant_id', item.restaurant_id)
        .eq('id', item.id)
        .select('*')
        .single()

      if (error) throw error
      onUpdated(data)
      setMessage('Routing saved.')
    } catch (error) {
      setMessage(error instanceof Error ? error.message : 'Could not save kitchen routing.')
    } finally {
      setSaving(false)
    }
  }

  return (
    <form className="menu-routing-form" onSubmit={saveRouting}>
      <label>Station
        <select onChange={(event) => setStationId(event.target.value)} value={stationId}>
          {stations.map((station) => <option key={station.id} value={station.id}>{station.name}</option>)}
        </select>
      </label>
      <label>Prep target (min)
        <input max="120" min="1" onChange={(event) => setPrepMinutes(event.target.value)} required type="number" value={prepMinutes} />
      </label>
      <button className="plain-button" disabled={saving} type="submit">{saving ? 'Saving…' : 'Save routing'}</button>
      {message && <small role="status">{message}</small>}
    </form>
  )
}

function MenuModifiers({
  groups,
  itemId,
  onGroupCreated,
  onOptionCreated,
  options,
  restaurantId,
  supabase,
}: MenuModifiersProps) {
  const [groupName, setGroupName] = useState('')
  const [minSelect, setMinSelect] = useState('0')
  const [maxSelect, setMaxSelect] = useState('1')
  const [groupId, setGroupId] = useState('')
  const [optionName, setOptionName] = useState('')
  const [optionPrice, setOptionPrice] = useState('0')
  const [saving, setSaving] = useState(false)
  const [errorMessage, setErrorMessage] = useState('')

  const activeGroupId = groups.some((group) => group.id === groupId)
    ? groupId
    : groups[0]?.id ?? ''

  async function createGroup(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setSaving(true)
    setErrorMessage('')

    try {
      const { data, error } = await supabase
        .from('menu_modifier_groups')
        .insert({
          restaurant_id: restaurantId,
          menu_item_id: itemId,
          name: groupName.trim(),
          min_select: Number(minSelect),
          max_select: Number(maxSelect),
          sort_order: groups.length,
        })
        .select('*')
        .single()

      if (error) throw error
      onGroupCreated(data)
      setGroupId(data.id)
      setGroupName('')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not add modifier group.')
    } finally {
      setSaving(false)
    }
  }

  async function createOption(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const parsedPrice = Number(optionPrice)
    const priceDeltaMinor = Math.round(parsedPrice * 100)
    if (!activeGroupId || !Number.isFinite(parsedPrice) || !Number.isSafeInteger(priceDeltaMinor) || priceDeltaMinor < 0 || priceDeltaMinor > 2147483647) {
      setErrorMessage('Choose a modifier group and enter a valid non-negative price.')
      return
    }

    setSaving(true)
    setErrorMessage('')
    try {
      const { data, error } = await supabase
        .from('menu_modifier_options')
        .insert({
          restaurant_id: restaurantId,
          group_id: activeGroupId,
          name: optionName.trim(),
          price_delta_minor: priceDeltaMinor,
        })
        .select('*')
        .single()

      if (error) throw error
      onOptionCreated(data)
      setOptionName('')
      setOptionPrice('0')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not add modifier option.')
    } finally {
      setSaving(false)
    }
  }

  return (
    <details className="modifier-management">
      <summary>Configure modifiers ({groups.length})</summary>
      {errorMessage && <p className="phase-message error" role="alert">{errorMessage}</p>}
      <form className="modifier-admin-form" onSubmit={createGroup}>
        <label>New group<input maxLength={60} onChange={(event) => setGroupName(event.target.value)} required value={groupName} /></label>
        <label>Required<input max="20" min="0" onChange={(event) => setMinSelect(event.target.value)} required type="number" value={minSelect} /></label>
        <label>Maximum<input max="20" min="1" onChange={(event) => setMaxSelect(event.target.value)} required type="number" value={maxSelect} /></label>
        <button className="plain-button" disabled={saving} type="submit">Add group</button>
      </form>
      {groups.length > 0 && (
        <form className="modifier-admin-form" onSubmit={createOption}>
          <label>Group
            <select onChange={(event) => setGroupId(event.target.value)} value={activeGroupId}>
              {groups.map((group) => <option key={group.id} value={group.id}>{group.name}</option>)}
            </select>
          </label>
          <label>Option<input maxLength={80} onChange={(event) => setOptionName(event.target.value)} required value={optionName} /></label>
          <label>Extra price (₹)<input min="0" onChange={(event) => setOptionPrice(event.target.value)} required step="0.01" type="number" value={optionPrice} /></label>
          <button className="plain-button" disabled={saving} type="submit">Add option</button>
        </form>
      )}
      {groups.map((group) => (
        <p className="modifier-admin-summary" key={group.id}>
          <strong>{group.name}</strong>: {options.filter((option) => option.group_id === group.id).map((option) => option.name).join(', ') || 'No options yet'}
        </p>
      ))}
    </details>
  )
}

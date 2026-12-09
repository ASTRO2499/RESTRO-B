import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { QRCodeCanvas } from 'qrcode.react'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database, Json, RestaurantRole } from '../lib/database.types'

type FloorPhaseProps = {
  supabase: SupabaseClient<Database>
  restaurantId: string
  restaurantName: string
  role: RestaurantRole
  waiterLabel: string
}

type Floor = Database['public']['Tables']['restaurant_floors']['Row']
type RestaurantTable = Database['public']['Tables']['restaurant_tables']['Row']
type TableSession = Database['public']['Tables']['table_sessions']['Row']
type MenuItem = Database['public']['Tables']['menu_items']['Row']
type ModifierGroup = Database['public']['Tables']['menu_modifier_groups']['Row']
type ModifierOption = Database['public']['Tables']['menu_modifier_options']['Row']
type Order = Database['public']['Tables']['orders']['Row']
type OrderItem = Database['public']['Tables']['order_items']['Row']
type ServiceRequest = Database['public']['Tables']['service_requests']['Row']
type GuestOrderSubmission = Database['public']['Tables']['guest_order_submissions']['Row']

type GuestOrderItem = {
  menu_item_id: string
  quantity: number
  notes: string
  modifier_option_ids: string[]
}

type GeneratedQr = {
  url: string
  expiresAt: string
}

const currency = new Intl.NumberFormat('en-IN', {
  style: 'currency',
  currency: 'INR',
})

function getErrorMessage(error: unknown, fallback: string) {
  if (error instanceof Error) return error.message
  if (typeof error === 'object' && error !== null && 'message' in error && typeof error.message === 'string') {
    return error.message
  }
  return fallback
}

const tableStatusLabels: Record<RestaurantTable['status'], string> = {
  free: 'Free',
  occupied: 'Occupied',
  ordered: 'Ordered',
  served: 'Served',
  bill_requested: 'Bill requested',
  cleaning: 'Cleaning',
}

const requestLabels: Record<ServiceRequest['request_type'], string> = {
  waiter: 'Call waiter',
  water: 'Water',
  bill: 'Request bill',
}

export function FloorPhase({ supabase, restaurantId, restaurantName, role, waiterLabel }: FloorPhaseProps) {
  const [floors, setFloors] = useState<Floor[]>([])
  const [tables, setTables] = useState<RestaurantTable[]>([])
  const [sessions, setSessions] = useState<TableSession[]>([])
  const [orders, setOrders] = useState<Order[]>([])
  const [orderItems, setOrderItems] = useState<OrderItem[]>([])
  const [menuItems, setMenuItems] = useState<MenuItem[]>([])
  const [modifierGroups, setModifierGroups] = useState<ModifierGroup[]>([])
  const [modifierOptions, setModifierOptions] = useState<ModifierOption[]>([])
  const [requests, setRequests] = useState<ServiceRequest[]>([])
  const [pendingOrders, setPendingOrders] = useState<GuestOrderSubmission[]>([])
  const [menuItemNames, setMenuItemNames] = useState<Record<string, string>>({})
  const [modifierNames, setModifierNames] = useState<Record<string, string>>({})
  const [floorName, setFloorName] = useState('')
  const [tableLabel, setTableLabel] = useState('')
  const [floorId, setFloorId] = useState('')
  const [capacity, setCapacity] = useState('4')
  const [orderSessionId, setOrderSessionId] = useState('')
  const [orderSearch, setOrderSearch] = useState('')
  const [orderQuantities, setOrderQuantities] = useState<Record<string, number>>({})
  const [orderNotes, setOrderNotes] = useState<Record<string, string>>({})
  const [orderModifiers, setOrderModifiers] = useState<Record<string, string[]>>({})
  const [orderIdempotencyKey, setOrderIdempotencyKey] = useState('')
  const [staffProfileName, setStaffProfileName] = useState('')
  const [staffProfileLoading, setStaffProfileLoading] = useState(role === 'waiter')
  const [qrByTable, setQrByTable] = useState<Record<string, GeneratedQr>>({})
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [errorMessage, setErrorMessage] = useState('')
  const [notice, setNotice] = useState('')

  const canManage = role === 'owner' || role === 'admin' || role === 'manager'
  const canTakeOrders = canManage || role === 'waiter'

  const loadFloorData = useCallback(async () => {
    try {
      const [floorResult, tableResult, sessionResult, requestResult, pendingOrderResult, menuResult, groupResult, optionResult] = await Promise.all([
        supabase
          .from('restaurant_floors')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('sort_order')
          .order('name'),
        supabase
          .from('restaurant_tables')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .order('label'),
        supabase
          .from('table_sessions')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .is('closed_at', null),
        supabase
          .from('service_requests')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .eq('status', 'open')
          .order('created_at', { ascending: true }),
        supabase
          .from('guest_order_submissions')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .eq('status', 'pending_approval')
          .order('submitted_at', { ascending: true }),
        supabase
          .from('menu_items')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .eq('is_available', true)
          .order('category')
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
      ])

      if (floorResult.error) throw floorResult.error
      if (tableResult.error) throw tableResult.error
      if (sessionResult.error) throw sessionResult.error
      if (requestResult.error) throw requestResult.error
      if (pendingOrderResult.error) throw pendingOrderResult.error
      if (menuResult.error) throw menuResult.error
      if (groupResult.error) throw groupResult.error
      if (optionResult.error) throw optionResult.error

      setFloors(floorResult.data)
      setTables(tableResult.data)
      setSessions(sessionResult.data)
      setMenuItems(menuResult.data)
      setModifierGroups(groupResult.data)
      setModifierOptions(optionResult.data)
      setRequests(requestResult.data)
      setPendingOrders(pendingOrderResult.data)

      const activeSessionIds = sessionResult.data.map((session) => session.id)
      if (activeSessionIds.length === 0) {
        setOrders([])
        setOrderItems([])
      } else {
        const { data: sessionOrders, error: sessionOrdersError } = await supabase
          .from('orders')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .in('table_session_id', activeSessionIds)
          .neq('status', 'cancelled')
          .order('created_at', { ascending: false })
        if (sessionOrdersError) throw sessionOrdersError
        setOrders(sessionOrders)

        if (sessionOrders.length === 0) {
          setOrderItems([])
        } else {
          const { data: sessionOrderItems, error: sessionOrderItemsError } = await supabase
            .from('order_items')
            .select('*')
            .eq('restaurant_id', restaurantId)
            .in('order_id', sessionOrders.map((order) => order.id))
          if (sessionOrderItemsError) throw sessionOrderItemsError
          setOrderItems(sessionOrderItems)
        }
      }

      const pendingItems = pendingOrderResult.data.flatMap((submission) => readGuestOrderItems(submission.items))
      const menuItemIds = [...new Set(pendingItems.map((item) => item.menu_item_id))]
      const modifierIds = [...new Set(pendingItems.flatMap((item) => item.modifier_option_ids))]
      if (menuItemIds.length > 0) {
        const { data, error } = await supabase
          .from('menu_items')
          .select('id, name')
          .eq('restaurant_id', restaurantId)
          .in('id', menuItemIds)
        if (error) throw error
        setMenuItemNames(Object.fromEntries(data.map((item) => [item.id, item.name])))
      } else {
        setMenuItemNames({})
      }
      if (modifierIds.length > 0) {
        const { data, error } = await supabase
          .from('menu_modifier_options')
          .select('id, name')
          .eq('restaurant_id', restaurantId)
          .in('id', modifierIds)
        if (error) throw error
        setModifierNames(Object.fromEntries(data.map((option) => [option.id, option.name])))
      } else {
        setModifierNames({})
      }
      setFloorId((current) => current || floorResult.data[0]?.id || '')
      setErrorMessage('')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not load floor and table data.')
    } finally {
      setLoading(false)
    }
  }, [restaurantId, supabase])

  useEffect(() => {
    let active = true
    queueMicrotask(() => {
      if (active) void loadFloorData()
    })
    const channel = supabase
      .channel(`floor-operations-${restaurantId}`)
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'restaurant_tables',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'table_sessions',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'orders',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'order_items',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'service_requests',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'guest_order_submissions',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'menu_items',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'menu_modifier_groups',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'menu_modifier_options',
        filter: `restaurant_id=eq.${restaurantId}`,
      }, () => void loadFloorData())
      .subscribe()

    return () => {
      active = false
      void supabase.removeChannel(channel)
    }
  }, [loadFloorData, restaurantId, supabase])

  useEffect(() => {
    let active = true
    if (role !== 'waiter') return undefined

    async function loadWaiterProfile() {
      try {
        const { data: userData, error: userError } = await supabase.auth.getUser()
        if (userError) throw userError
        if (!userData.user) throw new Error('Sign in again to load your waiter profile.')

        const { data: profile, error: profileError } = await supabase
          .from('restaurant_staff_profiles')
          .select('display_name')
          .eq('restaurant_id', restaurantId)
          .eq('user_id', userData.user.id)
          .maybeSingle()
        if (profileError) throw profileError
        if (active && profile?.display_name) setStaffProfileName(profile.display_name)
      } finally {
        if (active) setStaffProfileLoading(false)
      }
    }

    void loadWaiterProfile().catch((error: unknown) => {
      if (active) setErrorMessage(error instanceof Error ? error.message : 'Could not load your waiter profile.')
    })

    return () => {
      active = false
    }
  }, [restaurantId, role, supabase])

  async function addFloor(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setBusyAction('add-floor')
    setErrorMessage('')
    setNotice('')
    try {
      const { data, error } = await supabase
        .from('restaurant_floors')
        .insert({ restaurant_id: restaurantId, name: floorName.trim(), sort_order: floors.length })
        .select('*')
        .single()
      if (error) throw error
      setFloors((current) => [...current, data].sort((a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name)))
      setFloorId(data.id)
      setFloorName('')
      setNotice('Floor added.')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not add the floor.')
    } finally {
      setBusyAction(null)
    }
  }

  async function addTable(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const parsedCapacity = Number(capacity)
    if (!floorId || !Number.isInteger(parsedCapacity) || parsedCapacity < 1 || parsedCapacity > 30) {
      setErrorMessage('Choose a floor and enter a capacity between 1 and 30.')
      return
    }

    setBusyAction('add-table')
    setErrorMessage('')
    setNotice('')
    try {
      const { data, error } = await supabase
        .from('restaurant_tables')
        .insert({
          restaurant_id: restaurantId,
          floor_id: floorId,
          label: tableLabel.trim(),
          capacity: parsedCapacity,
        })
        .select('*')
        .single()
      if (error) throw error
      setTables((current) => [...current, data].sort((a, b) => a.label.localeCompare(b.label)))
      setTableLabel('')
      setNotice('Table added.')
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not add the table.')
    } finally {
      setBusyAction(null)
    }
  }

  async function openSession(table: RestaurantTable) {
    const guestCountInput = window.prompt(`How many guests are seated at ${table.label}?`, '2')
    if (guestCountInput === null) return
    const guestCount = Number(guestCountInput)
    if (!Number.isInteger(guestCount) || guestCount < 1 || guestCount > 30) {
      setErrorMessage('Guest count must be between 1 and 30.')
      return
    }

    setBusyAction(table.id)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('open_table_session', {
        p_restaurant_id: restaurantId,
        p_table_id: table.id,
        p_guest_count: guestCount,
      })
      if (error) throw error
      setNotice(`Session opened for ${table.label}.`)
      await loadFloorData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not open the table session.')
    } finally {
      setBusyAction(null)
    }
  }

  async function closeSession(table: RestaurantTable, session: TableSession) {
    if (!window.confirm(`Close the session at ${table.label} and move the table to cleaning?`)) return

    setBusyAction(table.id)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('close_table_session', {
        p_table_session_id: session.id,
      })
      if (error) throw error
      setNotice(`${table.label} moved to cleaning.`)
      await loadFloorData()
    } catch (error) {
      setErrorMessage(getErrorMessage(error, 'Could not close the table session.'))
    } finally {
      setBusyAction(null)
    }
  }

  function getReadyItemsForSession(sessionId: string) {
    const sessionOrderIds = new Set(orders
      .filter((order) => order.table_session_id === sessionId)
      .map((order) => order.id))
    return orderItems.filter((item) => sessionOrderIds.has(item.order_id) && item.kitchen_status === 'ready')
  }

  async function serveReadyItems(sessionId: string) {
    const readyItems = getReadyItemsForSession(sessionId)
    if (readyItems.length === 0) return

    const itemsByTicket = new Map<string, string[]>()
    for (const item of readyItems) {
      const ticketItems = itemsByTicket.get(item.kitchen_ticket_id) ?? []
      ticketItems.push(item.id)
      itemsByTicket.set(item.kitchen_ticket_id, ticketItems)
    }

    setBusyAction(`serve-${sessionId}`)
    setErrorMessage('')
    setNotice('')
    try {
      for (const [ticketId, itemIds] of itemsByTicket) {
        const { error } = await supabase.rpc('serve_kitchen_items', {
          p_ticket_id: ticketId,
          p_order_item_ids: itemIds,
        })
        if (error) throw error
      }
      setNotice('Ready items marked as served.')
      await loadFloorData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not mark ready items as served.')
      await loadFloorData()
    } finally {
      setBusyAction(null)
    }
  }

  async function markClean(table: RestaurantTable) {
    setBusyAction(table.id)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('mark_table_clean', { p_table_id: table.id })
      if (error) throw error
      setNotice(`${table.label} is free and ready for guests.`)
      await loadFloorData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not update the table status.')
    } finally {
      setBusyAction(null)
    }
  }

  async function toggleQr(table: RestaurantTable) {
    setBusyAction(`qr-${table.id}`)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('set_table_qr_enabled', {
        p_table_id: table.id,
        p_enabled: !table.qr_enabled,
      })
      if (error) throw error
      if (table.qr_enabled) {
        setQrByTable((current) => {
          const next = { ...current }
          delete next[table.id]
          return next
        })
      }
      setNotice(`QR ordering ${table.qr_enabled ? 'locked' : 'enabled'} for ${table.label}.`)
      await loadFloorData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not update QR access.')
    } finally {
      setBusyAction(null)
    }
  }

  function downloadQr(table: RestaurantTable) {
    const canvas = document.getElementById(`table-qr-code-${table.id}`)
    if (!(canvas instanceof HTMLCanvasElement)) {
      setErrorMessage('The QR image is not ready to download. Generate the table QR again.')
      return
    }

    const safeLabel = table.label.trim().replace(/[^a-zA-Z0-9_-]+/g, '-')
    const link = document.createElement('a')
    link.download = `restoflow-table-${safeLabel}-qr.png`
    link.href = canvas.toDataURL('image/png')
    link.click()
  }

  async function rotateQr(table: RestaurantTable) {
    setBusyAction(`rotate-${table.id}`)
    setErrorMessage('')
    setNotice('')
    try {
      const { data, error } = await supabase.rpc('rotate_table_qr_token', { p_table_id: table.id })
      if (error) throw error
      const generated = data[0]
      if (!generated) throw new Error('The QR token was not returned.')

      const guestUrl = new URL('/guest', window.location.origin)
      guestUrl.hash = new URLSearchParams({ token: generated.qr_token }).toString()
      setQrByTable((current) => ({
        ...current,
        [table.id]: { url: guestUrl.toString(), expiresAt: generated.expires_at },
      }))
      setNotice(`A new QR token was generated for ${table.label}; the previous one is revoked.`)
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not rotate the QR token.')
    } finally {
      setBusyAction(null)
    }
  }

  async function resolveRequest(request: ServiceRequest) {
    setBusyAction(request.id)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('resolve_service_request', { p_request_id: request.id })
      if (error) throw error
      setNotice(`${requestLabels[request.request_type]} marked complete.`)
      await loadFloorData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not resolve the service request.')
    } finally {
      setBusyAction(null)
    }
  }

  async function resolveGuestOrder(submission: GuestOrderSubmission, approve: boolean) {
    setBusyAction(`guest-order-${submission.id}`)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc(
        approve ? 'approve_guest_order_submission' : 'reject_guest_order_submission',
        { p_submission_id: submission.id },
      )
      if (error) throw error
      setNotice(approve ? 'Guest order approved and sent to the kitchen.' : 'Guest order declined.')
      await loadFloorData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not resolve the guest order.')
    } finally {
      setBusyAction(null)
    }
  }

  function toggleOrderModifier(itemId: string, group: ModifierGroup, optionId: string) {
    const groupOptionIds = new Set(
      modifierOptions
        .filter((option) => option.group_id === group.id)
        .map((option) => option.id),
    )
    setOrderModifiers((current) => {
      const selected = current[itemId] ?? []
      const selectedInGroup = selected.filter((id) => groupOptionIds.has(id))
      const selectedOutsideGroup = selected.filter((id) => !groupOptionIds.has(id))
      const nextInGroup = selectedInGroup.includes(optionId)
        ? selectedInGroup.filter((id) => id !== optionId)
        : group.max_select === 1
          ? [optionId]
          : selectedInGroup.length < group.max_select
            ? [...selectedInGroup, optionId]
            : selectedInGroup
      return { ...current, [itemId]: [...selectedOutsideGroup, ...nextInGroup] }
    })
    setOrderIdempotencyKey('')
  }

  function getWaiterOrderTotal() {
    return menuItems.reduce((total, item) => {
      const modifierDelta = (orderModifiers[item.id] ?? []).reduce((sum, optionId) => (
        sum + (modifierOptions.find((option) => option.id === optionId)?.price_delta_minor ?? 0)
      ), 0)
      return total + (item.price_minor + modifierDelta) * (orderQuantities[item.id] ?? 0)
    }, 0)
  }

  async function sendWaiterOrder(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const activeSession = sessions.find((session) => session.id === orderSessionId)
    if (!activeSession) {
      setErrorMessage('This table session is no longer open. Refresh the floor and try again.')
      return
    }

    const items = menuItems
      .filter((item) => (orderQuantities[item.id] ?? 0) > 0)
      .map((item) => ({
        menu_item_id: item.id,
        quantity: orderQuantities[item.id],
        notes: orderNotes[item.id]?.trim() ?? '',
        modifier_option_ids: orderModifiers[item.id] ?? [],
      }))

    if (items.length === 0 || items.some((item) => (
      !Number.isInteger(item.quantity) || item.quantity < 1 || item.quantity > 99
    ))) {
      setErrorMessage('Choose at least one menu item and keep each quantity between 1 and 99.')
      return
    }
    if (items.some((item) => modifierGroups.some((group) => {
      if (group.menu_item_id !== item.menu_item_id) return false
      const selectedCount = item.modifier_option_ids.filter((id) => modifierOptions.some((option) => (
        option.id === id && option.group_id === group.id
      ))).length
      return selectedCount < group.min_select || selectedCount > group.max_select
    }))) {
      setErrorMessage('Complete the required modifier choices before sending the order.')
      return
    }

    const idempotencyKey = orderIdempotencyKey || crypto.randomUUID()
    setOrderIdempotencyKey(idempotencyKey)
    setBusyAction(`order-${activeSession.id}`)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('create_waiter_table_order', {
        p_restaurant_id: restaurantId,
        p_table_session_id: activeSession.id,
        p_items: items,
        p_idempotency_key: idempotencyKey,
        p_waiter_label: staffProfileName || waiterLabel,
      })
      if (error) throw error

      setOrderSessionId('')
      setOrderSearch('')
      setOrderQuantities({})
      setOrderNotes({})
      setOrderModifiers({})
      setOrderIdempotencyKey('')
      setNotice('Order sent to the kitchen for this table.')
      await loadFloorData()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not send this order to the kitchen.')
    } finally {
      setBusyAction(null)
    }
  }

  const sessionsByTable = new Map(sessions.map((session) => [session.table_id, session]))
  const visibleOrderMenu = menuItems.filter((item) => (
    `${item.name} ${item.category}`.toLowerCase().includes(orderSearch.trim().toLowerCase())
  ))
  function getTableSubtotal(sessionId: string) {
    const tableOrderIds = new Set(orders.filter((order) => order.table_session_id === sessionId).map((order) => order.id))
    return orderItems
      .filter((item) => tableOrderIds.has(item.order_id))
      .reduce((subtotal, item) => subtotal + item.unit_price_minor * item.quantity, 0)
  }

  return (
    <section className="phase-page">
      <div className="phase-heading">
        <div>
          <p className="section-eyebrow">FLOOR PHASE</p>
          <h1>Floor and tables</h1>
          <p>{restaurantName} · Manage table sessions, QR access, and guest service requests.</p>
        </div>
        <button className="plain-button" onClick={() => void loadFloorData()} type="button">Refresh floor</button>
      </div>

      {errorMessage && <p className="phase-message error" role="alert">{errorMessage}</p>}
      {notice && <p className="phase-message success" role="status">{notice}</p>}

      {requests.length > 0 && (
        <article className="phase-card service-request-card">
          <div className="card-heading">
            <div><h2>Guest requests</h2><p>Open requests from active table sessions.</p></div>
            <span className="count-pill">{requests.length}</span>
          </div>
          <div className="service-request-list">
            {requests.map((request) => {
              const table = tables.find((entry) => entry.id === request.table_id)
              return (
                <div className="service-request-row" key={request.id}>
                  <span><strong>{table?.label ?? 'Table'}</strong><small>{requestLabels[request.request_type]} · {new Date(request.created_at).toLocaleTimeString()}</small></span>
                  <button className="plain-button" disabled={busyAction === request.id} onClick={() => void resolveRequest(request)} type="button">
                    {busyAction === request.id ? 'Saving…' : 'Mark handled'}
                  </button>
                </div>
              )
            })}
          </div>
        </article>
      )}

      {pendingOrders.length > 0 && (
        <article className="phase-card service-request-card">
          <div className="card-heading">
            <div><h2>Guest orders awaiting approval</h2><p>The first QR order for each table session needs staff approval.</p></div>
            <span className="count-pill">{pendingOrders.length}</span>
          </div>
          <div className="service-request-list">
            {pendingOrders.map((submission) => {
              const session = sessions.find((entry) => entry.id === submission.table_session_id)
              const table = session && tables.find((entry) => entry.id === session.table_id)
              const items = readGuestOrderItems(submission.items)
              return (
                <div className="guest-order-review" key={submission.id}>
                  <div className="guest-order-review-heading">
                    <span><strong>{table?.label ?? 'Table'}{submission.guest_label ? ` · ${submission.guest_label}` : ''}</strong>
                      <small>Submitted {new Date(submission.submitted_at).toLocaleTimeString()}</small>
                    </span>
                    <span className="table-state occupied">Needs approval</span>
                  </div>
                  <ul className="guest-order-review-items">
                    {items.map((item, index) => (
                      <li key={`${submission.id}-${index}`}>
                        <span>{item.quantity} × {menuItemNames[item.menu_item_id] ?? 'Unavailable menu item'}</span>
                        {item.modifier_option_ids.length > 0 && (
                          <small>{item.modifier_option_ids.map((id) => modifierNames[id] ?? 'Option').join(', ')}</small>
                        )}
                        {item.notes && <small>Note: {item.notes}</small>}
                      </li>
                    ))}
                    {items.length === 0 && <li><span>Order details could not be read.</span></li>}
                  </ul>
                  <div className="guest-order-review-actions">
                    <button
                      className="plain-button"
                      disabled={busyAction === `guest-order-${submission.id}`}
                      onClick={() => void resolveGuestOrder(submission, false)}
                      type="button"
                    >Decline</button>
                    <button
                      className="solid-button compact"
                      disabled={busyAction === `guest-order-${submission.id}`}
                      onClick={() => void resolveGuestOrder(submission, true)}
                      type="button"
                    >{busyAction === `guest-order-${submission.id}` ? 'Saving…' : 'Approve order'}</button>
                  </div>
                </div>
              )
            })}
          </div>
        </article>
      )}

      {canManage && (
        <article className="phase-card">
          <div className="card-heading">
            <div><h2>Configure floor</h2><p>Create floors, then assign tables to them.</p></div>
          </div>
          <div className="floor-setup-forms">
            <form className="inline-form" onSubmit={addFloor}>
              <label>Floor name<input maxLength={60} onChange={(event) => setFloorName(event.target.value)} required value={floorName} /></label>
              <button className="solid-button compact" disabled={busyAction === 'add-floor'} type="submit">{busyAction === 'add-floor' ? 'Adding…' : 'Add floor'}</button>
            </form>
            {floors.length > 0 && (
              <form className="inline-form" onSubmit={addTable}>
                <label>Floor
                  <select onChange={(event) => setFloorId(event.target.value)} value={floorId}>
                    {floors.map((floor) => <option key={floor.id} value={floor.id}>{floor.name}</option>)}
                  </select>
                </label>
                <label>Table label<input maxLength={40} onChange={(event) => setTableLabel(event.target.value)} required value={tableLabel} /></label>
                <label>Capacity<input max="30" min="1" onChange={(event) => setCapacity(event.target.value)} required type="number" value={capacity} /></label>
                <button className="solid-button compact" disabled={busyAction === 'add-table'} type="submit">{busyAction === 'add-table' ? 'Adding…' : 'Add table'}</button>
              </form>
            )}
          </div>
        </article>
      )}

      {loading ? <p className="empty-copy">Loading floor…</p> : floors.length === 0 ? (
        <div className="phase-card kitchen-empty">
          <h2>No floors configured</h2>
          <p>{canManage ? 'Create a floor to start adding tables.' : 'Ask a manager to configure the restaurant floor.'}</p>
        </div>
      ) : (
        <div className="floor-list">
          {floors.map((floor) => {
            const floorTables = tables.filter((table) => table.floor_id === floor.id)
            return (
              <article className="phase-card" key={floor.id}>
                <div className="card-heading">
                  <div><h2>{floor.name}</h2><p>{floorTables.length} {floorTables.length === 1 ? 'table' : 'tables'}</p></div>
                </div>
                {floorTables.length === 0 ? <p className="empty-copy">No tables on this floor yet.</p> : (
                  <div className="floor-table-grid">
                    {floorTables.map((table) => {
                      const session = sessionsByTable.get(table.id)
                      const generatedQr = qrByTable[table.id]
                      const readyItems = session && role === 'waiter' ? getReadyItemsForSession(session.id) : []
                      return (
                        <article className={`floor-table-card ${table.status}`} key={table.id}>
                          <header>
                            <div><strong>{table.label}</strong><small>Capacity {table.capacity}</small></div>
                            <span className={`table-state ${table.status}`}>{tableStatusLabels[table.status]}</span>
                          </header>
                          {session && (
                            <p className="table-session-meta">
                              <span>{session.guest_count} guests · Opened {new Date(session.opened_at).toLocaleTimeString()}</span>
                              <strong>Subtotal {currency.format(getTableSubtotal(session.id) / 100)}</strong>
                            </p>
                          )}
                          {session && readyItems.length > 0 && (
                            <div className="waiter-ready-items">
                              <span>{readyItems.map((item) => `${item.quantity}× ${item.name_snapshot}`).join(' · ')}</span>
                              <button
                                className="plain-button"
                                disabled={busyAction === `serve-${session.id}`}
                                onClick={() => void serveReadyItems(session.id)}
                                type="button"
                              >
                                {busyAction === `serve-${session.id}` ? 'Updating…' : `Mark ${readyItems.length} ready ${readyItems.length === 1 ? 'item' : 'items'} served`}
                              </button>
                            </div>
                          )}
                          <div className="table-actions">
                            {session ? (
                              <>
                                {canTakeOrders && (
                                  <button
                                    className="solid-button compact"
                                    onClick={() => {
                                      setOrderSessionId((current) => current === session.id ? '' : session.id)
                                      setOrderSearch('')
                                      setOrderQuantities({})
                                      setOrderNotes({})
                                      setOrderModifiers({})
                                      setOrderIdempotencyKey('')
                                      setErrorMessage('')
                                    }}
                                    type="button"
                                  >
                                    {orderSessionId === session.id ? 'Close order panel' : 'Take order'}
                                  </button>
                                )}
                                <button className="plain-button" disabled={busyAction === table.id} onClick={() => void closeSession(table, session)} type="button">
                                  Close session
                                </button>
                              </>
                            ) : table.status === 'cleaning' ? (
                              <button className="plain-button" disabled={busyAction === table.id} onClick={() => void markClean(table)} type="button">
                                Mark clean
                              </button>
                            ) : (
                              <button className="plain-button" disabled={busyAction === table.id} onClick={() => void openSession(table)} type="button">
                                Open session
                              </button>
                            )}
                            {canManage && (
                              <>
                                <button className="plain-button" disabled={busyAction === `qr-${table.id}`} onClick={() => void toggleQr(table)} type="button">
                                  {table.qr_enabled ? 'Lock QR' : 'Enable QR'}
                                </button>
                                <button className="plain-button" disabled={!table.qr_enabled || busyAction === `rotate-${table.id}`} onClick={() => void rotateQr(table)} type="button">
                                  {busyAction === `rotate-${table.id}` ? 'Generating…' : 'Rotate QR'}
                                </button>
                              </>
                            )}
                          </div>
                          {session && orderSessionId === session.id && (
                            <form className="waiter-order-form" onSubmit={sendWaiterOrder}>
                              <div className="waiter-order-heading">
                                <span><strong>New order for {table.label}</strong><small>Menu items are sent straight to the matching kitchen station.</small></span>
                              </div>
                              <label className="waiter-menu-search">Find a dish
                                <input
                                  onChange={(event) => setOrderSearch(event.target.value)}
                                  placeholder="Search menu or category"
                                  value={orderSearch}
                                />
                              </label>
                              {menuItems.length === 0 ? (
                                <p className="empty-copy">There are no available menu items. Ask a manager to check the menu.</p>
                              ) : (
                                <div className="waiter-order-menu">
                                  {visibleOrderMenu.map((item) => {
                                    const quantity = orderQuantities[item.id] ?? 0
                                    return (
                                      <div className="waiter-order-menu-item" key={item.id}>
                                        <label className="waiter-order-item-main">
                                          <span><strong>{item.name}</strong><small>{item.category} · {currency.format(item.price_minor / 100)}</small></span>
                                          <input
                                            aria-label={`Quantity of ${item.name}`}
                                            max="99"
                                            min="0"
                                            onChange={(event) => {
                                              setOrderQuantities((current) => ({ ...current, [item.id]: Number(event.target.value) }))
                                              setOrderIdempotencyKey('')
                                            }}
                                            type="number"
                                            value={quantity}
                                          />
                                        </label>
                                        {quantity > 0 && (
                                          <>
                                            <input
                                              aria-label={`Kitchen note for ${item.name}`}
                                              className="item-note-input"
                                              maxLength={300}
                                              onChange={(event) => {
                                                setOrderNotes((current) => ({ ...current, [item.id]: event.target.value }))
                                                setOrderIdempotencyKey('')
                                              }}
                                              placeholder="Kitchen note (optional)"
                                              value={orderNotes[item.id] ?? ''}
                                            />
                                            {modifierGroups
                                              .filter((group) => group.menu_item_id === item.id)
                                              .map((group) => {
                                                const options = modifierOptions.filter((option) => option.group_id === group.id)
                                                const selected = orderModifiers[item.id] ?? []
                                                const selectedInGroup = selected.filter((id) => options.some((option) => option.id === id))
                                                return (
                                                  <fieldset className="modifier-picker" key={group.id}>
                                                    <legend>{group.name}{group.min_select > 0 ? ` · choose ${group.min_select}–${group.max_select}` : ` · choose up to ${group.max_select}`}</legend>
                                                    {options.map((option) => (
                                                      <label key={option.id}>
                                                        <input
                                                          checked={selected.includes(option.id)}
                                                          disabled={
                                                            group.max_select > 1
                                                            && !selected.includes(option.id)
                                                            && selectedInGroup.length >= group.max_select
                                                          }
                                                          name={`waiter-modifier-${item.id}-${group.id}`}
                                                          onChange={() => toggleOrderModifier(item.id, group, option.id)}
                                                          type="checkbox"
                                                        />
                                                        <span>{option.name}{option.price_delta_minor > 0 ? ` (+${currency.format(option.price_delta_minor / 100)})` : ''}</span>
                                                      </label>
                                                    ))}
                                                  </fieldset>
                                                )
                                              })}
                                          </>
                                        )}
                                      </div>
                                    )
                                  })}
                                  {visibleOrderMenu.length === 0 && <p className="empty-copy">No dishes match that search.</p>}
                                </div>
                              )}
                              {menuItems.length > 0 && (
                                <>
                                  <div className="order-total"><span>Subtotal</span><strong>{currency.format(getWaiterOrderTotal() / 100)}</strong></div>
                                  <button
                                    className="solid-button full-width"
                                    disabled={(role === 'waiter' && staffProfileLoading) || busyAction === `order-${session.id}` || getWaiterOrderTotal() <= 0}
                                    type="submit"
                                  >
                                    {role === 'waiter' && staffProfileLoading
                                      ? 'Loading waiter profile…'
                                      : busyAction === `order-${session.id}`
                                        ? 'Sending to kitchen…'
                                        : 'Send order to kitchen'}
                                  </button>
                                </>
                              )}
                            </form>
                          )}
                          {generatedQr && (
                            <div className="table-qr-panel">
                              <QRCodeCanvas
                                id={`table-qr-code-${table.id}`}
                                value={generatedQr.url}
                                size={400}
                                style={{ width: 144, height: 144 }}
                                level="M"
                                includeMargin
                              />
                              <a href={generatedQr.url} rel="noreferrer" target="_blank">Open guest link</a>
                              <small>Expires {new Date(generatedQr.expiresAt).toLocaleDateString()}</small>
                              <button className="plain-button" onClick={() => downloadQr(table)} type="button">Download QR PNG</button>
                            </div>
                          )}
                        </article>
                      )
                    })}
                  </div>
                )}
              </article>
            )
          })}
        </div>
      )}
    </section>
  )
}

function readGuestOrderItems(value: Json): GuestOrderItem[] {
  if (!Array.isArray(value)) return []
  return value.flatMap((entry) => {
    if (typeof entry !== 'object' || entry === null || Array.isArray(entry)) return []
    const menuItemId = entry.menu_item_id
    const quantity = entry.quantity
    const notes = entry.notes
    const modifierIds = entry.modifier_option_ids
    if (typeof menuItemId !== 'string' || typeof quantity !== 'number') return []
    return [{
      menu_item_id: menuItemId,
      quantity,
      notes: typeof notes === 'string' ? notes : '',
      modifier_option_ids: Array.isArray(modifierIds)
        ? modifierIds.filter((id): id is string => typeof id === 'string')
        : [],
    }]
  })
}

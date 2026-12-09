import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database, RestaurantRole } from '../lib/database.types'

type KitchenPhaseProps = {
  supabase: SupabaseClient<Database>
  restaurantId: string
  role: RestaurantRole
}

type Ticket = Database['public']['Tables']['kitchen_tickets']['Row']
type OrderItem = Database['public']['Tables']['order_items']['Row']
type TicketOrder = Pick<Database['public']['Tables']['orders']['Row'], 'id' | 'display_number' | 'table_label' | 'waiter_label'>
type TicketWithItems = Ticket & {
  items: OrderItem[]
  order: TicketOrder
  stationName: string
}

const ticketActions: Partial<Record<Ticket['status'], string>> = {
  queued: 'Start preparing',
  preparing: 'Mark all ready',
}

function formatDuration(seconds: number) {
  const minutes = Math.floor(seconds / 60)
  const remainingSeconds = seconds % 60
  return `${String(minutes).padStart(2, '0')}:${String(remainingSeconds).padStart(2, '0')}`
}

function elapsedSeconds(startedAt: string | null, now: number) {
  if (!startedAt) return 0
  return Math.max(0, Math.floor((now - new Date(startedAt).getTime()) / 1000))
}

export function KitchenPhase({ supabase, restaurantId, role }: KitchenPhaseProps) {
  const [tickets, setTickets] = useState<TicketWithItems[]>([])
  const [loading, setLoading] = useState(true)
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [errorMessage, setErrorMessage] = useState('')
  const [notice, setNotice] = useState('')
  const [now, setNow] = useState(0)

  const loadTickets = useCallback(async () => {
    try {
      const { data: ticketRows, error: ticketError } = await supabase
        .from('kitchen_tickets')
        .select('*')
        .eq('restaurant_id', restaurantId)
        .in('status', ['queued', 'preparing', 'ready', 'partially_served'])
        .order('created_at', { ascending: true })

      if (ticketError) throw ticketError

      if (ticketRows.length === 0) {
        setErrorMessage('')
        setTickets([])
        return
      }

      const ticketIds = ticketRows.map((ticket) => ticket.id)
      const orderIds = [...new Set(ticketRows.map((ticket) => ticket.order_id))]
      const stationIds = [...new Set(ticketRows.map((ticket) => ticket.station_id))]
      const [itemResult, orderResult, stationResult] = await Promise.all([
        supabase
          .from('order_items')
          .select('*')
          .eq('restaurant_id', restaurantId)
          .in('kitchen_ticket_id', ticketIds)
          .order('created_at'),
        supabase
          .from('orders')
          .select('id, display_number, table_label, waiter_label')
          .eq('restaurant_id', restaurantId)
          .in('id', orderIds),
        supabase
          .from('kitchen_stations')
          .select('id, name')
          .eq('restaurant_id', restaurantId)
          .in('id', stationIds),
      ])

      if (itemResult.error) throw itemResult.error
      if (orderResult.error) throw orderResult.error
      if (stationResult.error) throw stationResult.error

      const itemsByTicket = new Map<string, OrderItem[]>()
      for (const item of itemResult.data) {
        const ticketItems = itemsByTicket.get(item.kitchen_ticket_id) ?? []
        ticketItems.push(item)
        itemsByTicket.set(item.kitchen_ticket_id, ticketItems)
      }
      const ordersById = new Map(orderResult.data.map((order) => [order.id, order]))
      const stationsById = new Map(stationResult.data.map((station) => [station.id, station.name]))
      const ticketsWithItems = ticketRows.flatMap((ticket) => {
        const order = ordersById.get(ticket.order_id)
        if (!order) return []
        return [{
          ...ticket,
          items: itemsByTicket.get(ticket.id) ?? [],
          order,
          stationName: stationsById.get(ticket.station_id) ?? 'Kitchen station',
        }]
      })

      setErrorMessage('')
      setTickets(ticketsWithItems)
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not load kitchen tickets.')
    } finally {
      setLoading(false)
    }
  }, [restaurantId, supabase])

  useEffect(() => {
    let active = true
    queueMicrotask(() => {
      if (active) void loadTickets()
    })
    const channel = supabase
      .channel(`kitchen-tickets-${restaurantId}`)
      .on(
        'postgres_changes',
        {
          event: '*',
          schema: 'public',
          table: 'kitchen_tickets',
          filter: `restaurant_id=eq.${restaurantId}`,
        },
        () => void loadTickets(),
      )
      .subscribe()

    return () => {
      active = false
      void supabase.removeChannel(channel)
    }
  }, [loadTickets, restaurantId, supabase])

  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 1000)
    return () => window.clearInterval(timer)
  }, [])

  async function updateTicket(ticket: TicketWithItems) {
    const action = ticket.status === 'queued' ? 'start_kitchen_ticket' : 'mark_kitchen_ticket_ready'
    if (!ticketActions[ticket.status]) return

    setBusyAction(ticket.id)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc(action, { p_ticket_id: ticket.id })
      if (error) throw error
      await loadTickets()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not update the kitchen ticket.')
    } finally {
      setBusyAction(null)
    }
  }

  async function serveItems(ticket: TicketWithItems, itemIds?: string[]) {
    const actionId = itemIds?.join(',') ?? ticket.id
    setBusyAction(actionId)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('serve_kitchen_items', {
        p_ticket_id: ticket.id,
        p_order_item_ids: itemIds ?? null,
      })
      if (error) throw error
      setNotice(itemIds ? 'Ready item marked served.' : 'All ready items on this ticket marked served.')
      await loadTickets()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not mark the item served.')
    } finally {
      setBusyAction(null)
    }
  }

  async function cancelItem(item: OrderItem) {
    const reason = window.prompt(`Why is ${item.name_snapshot} being cancelled?`)
    if (reason === null) return

    setBusyAction(item.id)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('cancel_kitchen_item', {
        p_order_item_id: item.id,
        p_reason: reason.trim(),
      })
      if (error) throw error
      setNotice(item.kitchen_started_at ? 'Item cancelled and wastage recorded.' : 'Item cancelled.')
      await loadTickets()
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not cancel the kitchen item.')
    } finally {
      setBusyAction(null)
    }
  }

  async function markUnavailable(item: OrderItem) {
    setBusyAction(`unavailable-${item.id}`)
    setErrorMessage('')
    setNotice('')
    try {
      const { error } = await supabase.rpc('mark_menu_item_unavailable', {
        p_restaurant_id: restaurantId,
        p_menu_item_id: item.menu_item_id,
      })
      if (error) throw error
      setNotice(`${item.name_snapshot} marked out of stock for new orders.`)
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not mark this item out of stock.')
    } finally {
      setBusyAction(null)
    }
  }

  const canWorkTickets = role === 'owner' || role === 'admin' || role === 'manager' || role === 'kitchen' || role === 'waiter'
  const canServe = role === 'owner' || role === 'admin' || role === 'manager' || role === 'waiter'
  const canApproveCancellation = role === 'owner' || role === 'admin' || role === 'manager'
  const ticketsByStation = tickets.reduce((groups, ticket) => {
    const stationTickets = groups.get(ticket.stationName) ?? []
    stationTickets.push(ticket)
    groups.set(ticket.stationName, stationTickets)
    return groups
  }, new Map<string, TicketWithItems[]>())

  if (!canWorkTickets) {
    return <p className="phase-message error" role="alert">Your restaurant role does not allow access to the kitchen queue.</p>
  }

  return (
    <section className="phase-page">
      <div className="phase-heading">
        <div>
          <p className="section-eyebrow">KITCHEN PHASE</p>
          <h1>Kitchen display</h1>
          <p>Station-routed tickets, prep timers, out-of-stock controls, and ready-item service updates.</p>
        </div>
        <button className="plain-button" onClick={() => void loadTickets()} type="button">Refresh tickets</button>
      </div>

      {errorMessage && <p className="phase-message error" role="alert">{errorMessage}</p>}
      {notice && <p className="phase-message success" role="status">{notice}</p>}

      {loading ? <p className="empty-copy">Loading kitchen queue…</p> : tickets.length === 0 ? (
        <div className="phase-card kitchen-empty">
          <span className="empty-kitchen-mark">✓</span>
          <h2>Kitchen is clear</h2>
          <p>When an owner or waiter sends an order, each station’s ticket appears here in real time.</p>
        </div>
      ) : (
        <div className="station-ticket-groups">
          {[...ticketsByStation.entries()].map(([stationName, stationTickets]) => (
            <section className="station-ticket-group" key={stationName}>
              <header className="station-group-heading">
                <h2>{stationName}</h2>
                <span>{stationTickets.length} {stationTickets.length === 1 ? 'ticket' : 'tickets'}</span>
              </header>
              <div className="kitchen-ticket-grid">
                {stationTickets.map((ticket) => (
            <article className={`kitchen-ticket ${ticket.status}`} key={ticket.id}>
              <header className="ticket-heading">
                <div>
                  <span className="ticket-number">{ticket.stationName} · KOT #{String(ticket.display_number).padStart(3, '0')}</span>
                  <small>Order #{String(ticket.order.display_number).padStart(3, '0')} · {ticket.order.table_label}{ticket.order.waiter_label ? ` · ${ticket.order.waiter_label}` : ''}</small>
                </div>
                <span className={`ticket-status ${ticket.status}`}>{ticket.status.replace('_', ' ')}</span>
              </header>
              <div className="ticket-items">
                {ticket.items.map((item) => {
                  const elapsed = elapsedSeconds(item.kitchen_started_at, now)
                  const overdue = item.kitchen_status === 'preparing' && elapsed > item.target_prep_seconds
                  const modifiers = Array.isArray(item.modifiers)
                    ? item.modifiers.flatMap((modifier) => {
                      if (typeof modifier !== 'object' || modifier === null || Array.isArray(modifier)) return []
                      const name = modifier.name
                      const group = modifier.group
                      return typeof name === 'string'
                        ? [`${typeof group === 'string' ? `${group}: ` : ''}${name}`]
                        : []
                    })
                    : []
                  const mayCancel = ['queued', 'preparing', 'ready'].includes(item.kitchen_status)
                    && (item.kitchen_started_at === null || canApproveCancellation)
                  const busy = busyAction === item.id
                  return (
                    <div className={`ticket-item ${overdue ? 'overdue' : ''}`} key={item.id}>
                      <span className="ticket-quantity">{item.quantity}×</span>
                      <span className="ticket-item-name">{item.name_snapshot}</span>
                      <span className={`item-kitchen-status ${item.kitchen_status}`}>{item.kitchen_status}</span>
                      {item.kitchen_started_at && (
                        <small className={`prep-timer ${overdue ? 'overdue' : ''}`} aria-label={`Prep time ${formatDuration(elapsed)}`}>
                          {formatDuration(elapsed)}{overdue ? ' · delayed' : ''}
                        </small>
                      )}
                      {modifiers.length > 0 && <small className="ticket-modifiers">{modifiers.join(' · ')}</small>}
                      {item.notes && <small className="ticket-note">Note: {item.notes}</small>}
                      {(mayCancel || (canServe && item.kitchen_status === 'ready')) && (
                        <div className="ticket-item-actions">
                          {canServe && item.kitchen_status === 'ready' && (
                            <button
                              className="plain-button"
                              disabled={busyAction === item.id}
                              onClick={() => void serveItems(ticket, [item.id])}
                              type="button"
                            >
                              {busy ? 'Saving…' : 'Serve item'}
                            </button>
                          )}
                          {mayCancel && (
                            <button
                              className="plain-button"
                              disabled={busyAction === item.id}
                              onClick={() => void cancelItem(item)}
                              type="button"
                            >
                              Cancel item
                            </button>
                          )}
                        </div>
                      )}
                      {role === 'kitchen' && item.kitchen_status !== 'cancelled' && (
                        <button
                          className="out-of-stock-button"
                          disabled={busyAction === `unavailable-${item.id}`}
                          onClick={() => void markUnavailable(item)}
                          type="button"
                        >
                          {busyAction === `unavailable-${item.id}` ? 'Updating…' : '86 · Mark out of stock'}
                        </button>
                      )}
                    </div>
                  )
                })}
              </div>
              <footer className="ticket-footer">
                <span>{ticket.items.length} {ticket.items.length === 1 ? 'line item' : 'line items'}</span>
                {ticketActions[ticket.status] && (
                  <button
                    className="solid-button compact"
                    disabled={busyAction === ticket.id}
                    onClick={() => void updateTicket(ticket)}
                    type="button"
                  >
                    {busyAction === ticket.id ? 'Updating…' : ticketActions[ticket.status]}
                  </button>
                )}
                {canServe && (ticket.status === 'ready' || ticket.status === 'partially_served') && (
                  <button
                    className="solid-button compact"
                    disabled={busyAction === ticket.id}
                    onClick={() => void serveItems(ticket)}
                    type="button"
                  >
                    {busyAction === ticket.id ? 'Updating…' : 'Serve all ready'}
                  </button>
                )}
                {ticket.status === 'ready' && <span className="ready-note">Waiting for service</span>}
              </footer>
            </article>
                ))}
              </div>
            </section>
          ))}
        </div>
      )}
    </section>
  )
}

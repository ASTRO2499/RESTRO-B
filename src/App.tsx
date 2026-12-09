import { lazy, Suspense, useEffect, useState } from 'react'
import type { Session, SupabaseClient } from '@supabase/supabase-js'
import { ChefHat, CreditCard, LayoutDashboard, Utensils } from 'lucide-react'
import { AuthScreen } from './components/AuthScreen'
import { RestaurantSetup } from './components/RestaurantSetup'
import type { Database, RestaurantRole } from './lib/database.types'
import { supabase } from './lib/supabase'
import { KitchenPhase } from './pages/KitchenPhase'
import { OwnerPhase } from './pages/OwnerPhase'
import './App.css'

const FloorPhase = lazy(() => import('./pages/FloorPhase').then((module) => ({ default: module.FloorPhase })))
const GuestPhase = lazy(() => import('./pages/GuestPhase').then((module) => ({ default: module.GuestPhase })))
const BillingPhase = lazy(() => import('./pages/BillingPhase').then((module) => ({ default: module.BillingPhase })))

type Restaurant = Database['public']['Tables']['restaurants']['Row']
type Phase = 'owner' | 'floor' | 'kitchen' | 'billing'

const roleLabels: Record<RestaurantRole, string> = {
  owner: 'Owner',
  admin: 'Admin',
  manager: 'Manager',
  waiter: 'Waiter',
  cashier: 'Cashier',
  kitchen: 'Kitchen',
  accountant: 'Accountant',
  investor: 'Investor',
}

function App() {
  const [session, setSession] = useState<Session | null>(null)
  const [authLoading, setAuthLoading] = useState(Boolean(supabase))
  const [authError, setAuthError] = useState('')

  useEffect(() => {
    if (!supabase) return

    let active = true
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, nextSession) => {
      if (active) {
        setSession(nextSession)
        setAuthError('')
      }
    })

    void supabase.auth.getSession()
      .then(({ data, error }) => {
        if (!active) return
        if (error) {
          setAuthError(error.message)
        } else {
          setSession(data.session)
        }
        setAuthLoading(false)
      })
      .catch((error: unknown) => {
        if (!active) return
        setAuthError(error instanceof Error ? error.message : 'Could not check the sign-in session.')
        setAuthLoading(false)
      })

    return () => {
      active = false
      subscription.unsubscribe()
    }
  }, [])

  if (!supabase) {
    return <SetupRequired />
  }

  if (window.location.pathname === '/guest') {
    return (
      <Suspense fallback={<LoadingScreen message="Opening table session…" />}>
        <GuestPhase supabase={supabase} />
      </Suspense>
    )
  }

  if (authLoading) {
    return <LoadingScreen message="Checking your sign-in…" />
  }

  if (!session) {
    return (
      <>
        {authError && <p className="global-error" role="alert">{authError}</p>}
        <AuthScreen supabase={supabase} />
      </>
    )
  }

  return <RestaurantWorkspace key={session.user.id} session={session} supabase={supabase} />
}

type RestaurantWorkspaceProps = {
  session: Session
  supabase: SupabaseClient<Database>
}

function RestaurantWorkspace({ session, supabase }: RestaurantWorkspaceProps) {
  const [restaurant, setRestaurant] = useState<Restaurant | null>(null)
  const [role, setRole] = useState<RestaurantRole | null>(null)
  const [membershipLoading, setMembershipLoading] = useState(true)
  const [membershipError, setMembershipError] = useState('')
  const [membershipRefresh, setMembershipRefresh] = useState(0)
  const [phase, setPhase] = useState<Phase>('owner')
  const [signOutError, setSignOutError] = useState('')
  const [pendingPaymentCount, setPendingPaymentCount] = useState(0)
  const [paymentNotificationError, setPaymentNotificationError] = useState('')

  useEffect(() => {
    let active = true

    async function loadMembership() {
      setMembershipLoading(true)
      setMembershipError('')

      const { data: memberships, error: membershipQueryError } = await supabase
        .from('restaurant_memberships')
        .select('restaurant_id, user_id, role, created_at')
        .eq('user_id', session.user.id)
        .order('created_at', { ascending: true })
        .limit(1)

      if (!active) return
      if (membershipQueryError) {
        setMembershipError(membershipQueryError.message)
        setMembershipLoading(false)
        return
      }

      const membership = memberships[0]
      if (!membership) {
        setRestaurant(null)
        setRole(null)
        setMembershipLoading(false)
        return
      }

      const { data: restaurantRow, error: restaurantQueryError } = await supabase
        .from('restaurants')
        .select('id, name, created_at, qr_ordering_mode, qr_first_order_approval')
        .eq('id', membership.restaurant_id)
        .single()

      if (!active) return
      if (restaurantQueryError) {
        setMembershipError(restaurantQueryError.message)
      } else {
        setRestaurant(restaurantRow)
        setRole(membership.role)
        setPhase(
          membership.role === 'kitchen'
            ? 'kitchen'
            : membership.role === 'waiter'
              ? 'floor'
              : membership.role === 'cashier' || membership.role === 'accountant'
                ? 'billing'
                : 'owner',
        )
      }
      setMembershipLoading(false)
    }

    void loadMembership().catch((error: unknown) => {
      if (!active) return
      setMembershipError(error instanceof Error ? error.message : 'Could not load restaurant access.')
      setMembershipLoading(false)
    })

    return () => {
      active = false
    }
  }, [membershipRefresh, session.user.id, supabase])

  useEffect(() => {
    if (!restaurant || !role || !['owner', 'admin', 'manager', 'cashier'].includes(role)) return

    let active = true
    const refreshPaymentCount = async () => {
      const { data, error } = await supabase.rpc('get_payment_collection_count', {
        p_restaurant_id: restaurant.id,
      })
      if (!active) return
      if (error) {
        setPaymentNotificationError(error.message)
      } else {
        setPaymentNotificationError('')
        setPendingPaymentCount(data)
      }
    }

    void refreshPaymentCount()
    const channel = supabase
      .channel(`payment-notifications-${restaurant.id}`)
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'table_sessions',
        filter: `restaurant_id=eq.${restaurant.id}`,
      }, () => void refreshPaymentCount())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'order_items',
        filter: `restaurant_id=eq.${restaurant.id}`,
      }, () => void refreshPaymentCount())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'bills',
        filter: `restaurant_id=eq.${restaurant.id}`,
      }, () => void refreshPaymentCount())
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'bill_payments',
        filter: `restaurant_id=eq.${restaurant.id}`,
      }, () => void refreshPaymentCount())
      .subscribe()

    return () => {
      active = false
      void supabase.removeChannel(channel)
    }
  }, [restaurant, role, supabase])

  async function signOut() {
    setSignOutError('')
    const { error } = await supabase.auth.signOut()
    if (error) setSignOutError(error.message)
  }

  if (membershipLoading) {
    return <LoadingScreen message="Loading restaurant access…" />
  }

  if (membershipError) {
    return (
      <main className="gate-screen">
        <section className="gate-card">
          <div className="gate-brand"><span className="brand-mark">R</span><strong>restoflow<span>.</span></strong></div>
          <h1>Could not load your workspace</h1>
          <p className="form-message error" role="alert">{membershipError}</p>
          <button className="solid-button" onClick={() => window.location.reload()} type="button">Try again</button>
        </section>
      </main>
    )
  }

  if (!restaurant || !role) {
    return (
      <RestaurantSetup
        email={session.user.email ?? 'your account'}
        isStaffAccount={session.user.user_metadata.account_type === 'staff'}
        onCheckAccess={() => setMembershipRefresh((current) => current + 1)}
        onCreated={(createdRestaurant) => {
          setRestaurant(createdRestaurant)
          setRole('owner')
        }}
        supabase={supabase}
      />
    )
  }

  const canManageOwnerPhase = role === 'owner' || role === 'admin' || role === 'manager'
  const canWorkKitchenPhase = canManageOwnerPhase || role === 'kitchen'
  const canWorkFloorPhase = canManageOwnerPhase || role === 'waiter'
  const canWorkBillingPhase = canManageOwnerPhase || role === 'cashier' || role === 'accountant'
  const activePhase = canManageOwnerPhase
    ? phase
    : role === 'waiter'
      ? 'floor'
      : role === 'cashier' || role === 'accountant'
      ? 'billing'
      : 'kitchen'

  return (
    <div className="workspace-shell">
      <aside className="workspace-sidebar">
        <div className="workspace-brand"><span className="brand-mark">R</span><strong>restoflow<span>.</span></strong></div>
        <div className="workspace-restaurant"><small>RESTAURANT</small><strong>{restaurant.name}</strong></div>
        <nav aria-label="Restaurant phases" className="phase-nav">
          {canManageOwnerPhase && (
            <button
              aria-current={activePhase === 'owner' ? 'page' : undefined}
              className={activePhase === 'owner' ? 'selected' : ''}
              onClick={() => setPhase('owner')}
              type="button"
            >
              <span className="nav-symbol"><LayoutDashboard aria-hidden="true" size={17} /></span> Overview
            </button>
          )}
          {canWorkFloorPhase && (
            <button
              aria-current={activePhase === 'floor' ? 'page' : undefined}
              className={activePhase === 'floor' ? 'selected' : ''}
              onClick={() => setPhase('floor')}
              type="button"
            >
              <span className="nav-symbol"><Utensils aria-hidden="true" size={17} /></span> Floor
            </button>
          )}
          {canWorkKitchenPhase && (
            <button
              aria-current={activePhase === 'kitchen' ? 'page' : undefined}
              className={activePhase === 'kitchen' ? 'selected' : ''}
              onClick={() => setPhase('kitchen')}
              type="button"
            >
              <span className="nav-symbol"><ChefHat aria-hidden="true" size={17} /></span> Kitchen
            </button>
          )}
          {canWorkBillingPhase && (
            <button
              aria-current={activePhase === 'billing' ? 'page' : undefined}
              className={activePhase === 'billing' ? 'selected' : ''}
              onClick={() => setPhase('billing')}
              type="button"
            >
              <span className="nav-symbol"><CreditCard aria-hidden="true" size={17} /></span> Billing
              {pendingPaymentCount > 0 && ['owner', 'admin', 'manager', 'cashier'].includes(role) && (
                <span className="nav-count-badge">{pendingPaymentCount}</span>
              )}
            </button>
          )}
        </nav>
        {paymentNotificationError && ['owner', 'admin', 'manager', 'cashier'].includes(role) && (
          <p className="sidebar-notice" role="alert">Payment notifications unavailable: {paymentNotificationError}</p>
        )}
        <div className="sidebar-account">
          <span className="account-avatar">{(session.user.email ?? 'RF').slice(0, 1).toUpperCase()}</span>
          <span><strong>{roleLabels[role]}</strong><small>{session.user.email}</small></span>
        </div>
      </aside>

      <main className="workspace-main">
        <header className="workspace-topbar">
          <div><small>{restaurant.name}</small><strong>{activePhase === 'owner' ? 'Owner workspace' : activePhase === 'floor' ? 'Floor operations' : activePhase === 'billing' ? 'Billing operations' : 'Kitchen display'}</strong></div>
          <div className="workspace-topbar-actions">
            <span className="connection-badge"><i /> Supabase connected</span>
            <button className="plain-button" onClick={() => void signOut()} type="button">Sign out</button>
          </div>
        </header>
        {signOutError && <p className="global-error inline" role="alert">{signOutError}</p>}
        <div className="workspace-content">
          {activePhase === 'owner' && canManageOwnerPhase ? (
            <OwnerPhase role={role} restaurantId={restaurant.id} supabase={supabase} />
          ) : activePhase === 'floor' && canWorkFloorPhase ? (
            <Suspense fallback={<LoadingScreen message="Loading floor operations…" />}>
              <FloorPhase
                role={role}
                restaurantId={restaurant.id}
                restaurantName={restaurant.name}
                supabase={supabase}
                waiterLabel={session.user.email?.split('@')[0] ?? 'Waiter'}
              />
            </Suspense>
          ) : activePhase === 'billing' && canWorkBillingPhase ? (
            <Suspense fallback={<LoadingScreen message="Loading billing operations…" />}>
              <BillingPhase role={role} restaurantId={restaurant.id} supabase={supabase} />
            </Suspense>
          ) : canWorkKitchenPhase ? (
            <KitchenPhase role={role} restaurantId={restaurant.id} supabase={supabase} />
          ) : (
            <section className="gate-card role-pending">
              <h1>Workspace coming soon</h1>
              <p>This account’s restaurant role does not have an implemented phase yet.</p>
            </section>
          )}
        </div>
      </main>
    </div>
  )
}

function SetupRequired() {
  return (
    <main className="gate-screen">
      <section className="gate-card setup-card">
        <div className="gate-brand"><span className="brand-mark">R</span><strong>restoflow<span>.</span></strong></div>
        <p className="gate-eyebrow">SUPABASE SETUP</p>
        <h1>Connect your workspace</h1>
        <p className="gate-description">Add your Supabase project URL and publishable key to a local environment file. Do not use a service-role key in the browser.</p>
        <ol className="setup-steps">
          <li>Copy <code>web/.env.example</code> to <code>web/.env.local</code>.</li>
          <li>Set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_PUBLISHABLE_KEY</code>.</li>
          <li>Apply the migration in <code>supabase/migrations</code> to your Supabase project.</li>
        </ol>
        <p className="form-message info">Then restart the Vite dev server and reload this page.</p>
      </section>
    </main>
  )
}

function LoadingScreen({ message }: { message: string }) {
  return <main className="loading-screen" aria-live="polite">{message}</main>
}

export default App

import { useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database } from '../lib/database.types'

type Restaurant = Database['public']['Tables']['restaurants']['Row']

type RestaurantSetupProps = {
  supabase: SupabaseClient<Database>
  email: string
  isStaffAccount: boolean
  onCreated: (restaurant: Restaurant) => void
  onCheckAccess: () => void
}

export function RestaurantSetup({ supabase, email, isStaffAccount, onCreated, onCheckAccess }: RestaurantSetupProps) {
  const [name, setName] = useState('')
  const [busy, setBusy] = useState(false)
  const [errorMessage, setErrorMessage] = useState('')
  const [staffMode, setStaffMode] = useState(isStaffAccount)

  async function switchToStaffMode() {
    setBusy(true)
    setErrorMessage('')
    try {
      const { error } = await supabase.auth.updateUser({ data: { account_type: 'staff' } })
      if (error) throw error
      setStaffMode(true)
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not switch to staff access.')
    } finally {
      setBusy(false)
    }
  }

  async function signOut() {
    setErrorMessage('')
    const { error } = await supabase.auth.signOut()
    if (error) setErrorMessage(error.message)
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setBusy(true)
    setErrorMessage('')

    try {
      const { data: restaurantId, error: createError } = await supabase.rpc('create_restaurant', {
        p_name: name.trim(),
      })

      if (createError) throw createError

      const { data: restaurant, error: fetchError } = await supabase
        .from('restaurants')
        .select('id, name, created_at, qr_ordering_mode, qr_first_order_approval')
        .eq('id', restaurantId)
        .single()

      if (fetchError) throw fetchError
      onCreated(restaurant)
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Could not create the restaurant.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <main className="gate-screen">
      <section className="gate-card">
        <div className="gate-brand"><span className="brand-mark">R</span><strong>restoflow<span>.</span></strong></div>
        {staffMode ? (
          <>
            <p className="gate-eyebrow">STAFF ACCESS</p>
            <h1>Waiting for restaurant access</h1>
            <p className="gate-description">Signed in as {email}. Give this email to the restaurant owner so they can add you as staff.</p>
            <p className="form-message info">After the owner adds your account, check access here. You do not need to create a restaurant.</p>
            {errorMessage && <p className="form-message error" role="alert">{errorMessage}</p>}
            <div className="gate-actions">
              <button className="solid-button" onClick={onCheckAccess} type="button">Check for team access</button>
              <button className="plain-button" onClick={() => void signOut()} type="button">Sign out</button>
            </div>
          </>
        ) : (
          <>
            <p className="gate-eyebrow">OWNER SETUP</p>
            <h1>Set up your restaurant</h1>
            <p className="gate-description">Signed in as {email}. This account will become the restaurant owner.</p>
            <p className="form-message info">Joining an existing restaurant? Ask its owner to add your confirmed account, then switch to staff access below.</p>
            <div className="gate-actions">
              <button className="plain-button" onClick={onCheckAccess} type="button">Check for team access</button>
              <button className="plain-button" disabled={busy} onClick={() => void switchToStaffMode()} type="button">
                I’m joining as staff
              </button>
            </div>
            <form className="gate-form" onSubmit={submit}>
              <label>
                Restaurant name
                <input
                  autoComplete="organization"
                  maxLength={100}
                  minLength={2}
                  onChange={(event) => setName(event.target.value)}
                  required
                  value={name}
                />
              </label>
              {errorMessage && <p className="form-message error" role="alert">{errorMessage}</p>}
              <button className="solid-button" disabled={busy} type="submit">
                {busy ? 'Creating workspace…' : 'Create restaurant'}
              </button>
            </form>
          </>
        )}
      </section>
    </main>
  )
}

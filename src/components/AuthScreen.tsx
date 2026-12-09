import { useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database } from '../lib/database.types'

type AuthScreenProps = {
  supabase: SupabaseClient<Database>
}

export function AuthScreen({ supabase }: AuthScreenProps) {
  const [mode, setMode] = useState<'sign-in' | 'sign-up'>('sign-in')
  const [accountType, setAccountType] = useState<'owner' | 'staff'>('staff')
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false)
  const [errorMessage, setErrorMessage] = useState('')
  const [successMessage, setSuccessMessage] = useState('')

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setBusy(true)
    setErrorMessage('')
    setSuccessMessage('')

    try {
      if (mode === 'sign-up') {
        const { data, error } = await supabase.auth.signUp({
          email: email.trim(),
          password,
          options: { data: { account_type: accountType } },
        })

        if (error) throw error
        if (!data.session) {
          setSuccessMessage(accountType === 'staff'
            ? 'Confirm your email, then sign in and share it with your restaurant owner for access.'
            : 'Check your email to confirm your account, then sign in.')
        }
      } else {
        const { error } = await supabase.auth.signInWithPassword({
          email: email.trim(),
          password,
        })

        if (error) throw error
      }
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Authentication failed.')
    } finally {
      setBusy(false)
    }
  }

  function changeMode(nextMode: 'sign-in' | 'sign-up') {
    setMode(nextMode)
    setErrorMessage('')
    setSuccessMessage('')
  }

  return (
    <main className="gate-screen">
      <section className="gate-card">
        <div className="gate-brand"><span className="brand-mark">R</span><strong>restoflow<span>.</span></strong></div>
        <p className="gate-eyebrow">RESTAURANT OPERATIONS</p>
        <h1>{mode === 'sign-in' ? 'Welcome back' : 'Create your account'}</h1>
        <p className="gate-description">
          {mode === 'sign-in'
            ? 'Sign in to open your restaurant workspace.'
            : accountType === 'staff'
              ? 'Create a staff account, then give your confirmed email to the restaurant owner.'
              : 'Create an account to set up your restaurant workspace.'}
        </p>

        <form className="gate-form" onSubmit={submit}>
          {mode === 'sign-up' && (
            <fieldset className="account-type-options">
              <legend>What are you signing up for?</legend>
              <label>
                <input
                  checked={accountType === 'staff'}
                  name="account-type"
                  onChange={() => setAccountType('staff')}
                  type="radio"
                />
                <span>Join a restaurant as staff</span>
              </label>
              <label>
                <input
                  checked={accountType === 'owner'}
                  name="account-type"
                  onChange={() => setAccountType('owner')}
                  type="radio"
                />
                <span>Create a restaurant as owner</span>
              </label>
            </fieldset>
          )}
          <label>
            Email
            <input
              autoComplete="email"
              onChange={(event) => setEmail(event.target.value)}
              required
              type="email"
              value={email}
            />
          </label>
          <label>
            Password
            <input
              autoComplete={mode === 'sign-in' ? 'current-password' : 'new-password'}
              minLength={8}
              onChange={(event) => setPassword(event.target.value)}
              required
              type="password"
              value={password}
            />
          </label>
          {errorMessage && <p className="form-message error" role="alert">{errorMessage}</p>}
          {successMessage && <p className="form-message success" role="status">{successMessage}</p>}
          <button className="solid-button" disabled={busy} type="submit">
            {busy ? 'Please wait…' : mode === 'sign-in' ? 'Sign in' : 'Create account'}
          </button>
        </form>

        <p className="gate-switch">
          {mode === 'sign-in' ? 'New to RestoFlow?' : 'Already have an account?'}
          {' '}
          <button
            onClick={() => changeMode(mode === 'sign-in' ? 'sign-up' : 'sign-in')}
            type="button"
          >
            {mode === 'sign-in' ? 'Create account' : 'Sign in'}
          </button>
        </p>
      </section>
    </main>
  )
}

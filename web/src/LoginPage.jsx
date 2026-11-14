import { useState } from 'react'
import { postData } from './api.js'

// Shown when nobody is signed in. onLogin receives { staffId, fullName }.
export default function LoginPage({ onLogin }) {
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)

  async function submit(e) {
    e.preventDefault()   // do not reload the page
    setError('')
    setBusy(true)
    try {
      // The API checks the password in the database (usp_Login) and, if it is
      // correct, answers with the user and sets the login cookie.
      const user = await postData('/auth/login', { username, password })
      onLogin(user)
    } catch (err) {
      // "Failed to fetch" = the browser could not reach the API at all.
      setError(err.message === 'Failed to fetch' ? 'Cannot reach the server. Is the API running?' : err.message)
      setPassword('')
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="login-page">
      <form className="login-card" onSubmit={submit}>
        <h1>
          Warehouse <span>Inventory</span>
        </h1>
        <p className="muted">Sign in with your staff account</p>

        <label>
          Username
          <input
            value={username}
            onChange={e => setUsername(e.target.value)}
            maxLength={30}
            autoComplete="username"
            autoFocus
            required
          />
        </label>

        <label>
          Password
          <input
            type="password"
            value={password}
            onChange={e => setPassword(e.target.value)}
            maxLength={100}
            autoComplete="current-password"
            required
          />
        </label>

        {error && <div className="login-error">{error}</div>}

        <button type="submit" disabled={busy}>
          {busy ? 'Signing in...' : 'Sign in'}
        </button>
      </form>
    </div>
  )
}

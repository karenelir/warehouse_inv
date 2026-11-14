import { useEffect, useState } from 'react'
import { fetchData, postData } from './api.js'
import LoginPage from './LoginPage.jsx'
import ProductsPage from './ProductsPage.jsx'
import MovementsPage from './MovementsPage.jsx'
import OrdersPage from './OrdersPage.jsx'

export default function App() {
  const [user, setUser] = useState(null)                // signed-in staff: { staffId, fullName }
  const [checking, setChecking] = useState(true)        // true while we ask the API "who am I?"
  const [page, setPage] = useState('products')
  const [product, setProduct] = useState(null)          // product selected on the Products page
  const [cart, setCart] = useState([])                  // lines of the order being prepared
  const [message, setMessage] = useState(null)          // { text, isError }

  // When the page opens (or is refreshed): if the browser still has a valid
  // login cookie, the API tells us who we are and we skip the login page.
  useEffect(() => {
    fetchData('/auth/me')
      .then(setUser)
      .catch(() => setUser(null))        // 401 = not signed in
      .finally(() => setChecking(false))
  }, [])

  // Shows a green (ok) or red (error) notification in the top-right corner.
  function notify(text, isError = false) {
    setMessage({ text, isError })
  }

  // The notification disappears by itself after 5 seconds.
  useEffect(() => {
    if (!message) return
    const timer = setTimeout(() => setMessage(null), 5000)
    return () => clearTimeout(timer)   // cancel the timer if a new message arrives first
  }, [message])

  async function signOut() {
    await postData('/auth/logout')     // the API deletes the cookie
    setUser(null)
    setCart([])
    setProduct(null)
    setMessage(null)
    setPage('products')
  }

  function addToCart(line) {
    // same product + location again: add the quantities together
    const existing = cart.find(l => l.productId === line.productId && l.locationId === line.locationId)
    if (existing) {
      setCart(cart.map(l => (l === existing ? { ...l, quantity: l.quantity + line.quantity } : l)))
    } else {
      setCart([...cart, line])
    }
    notify(`Added ${line.quantity} x ${line.sku} to the order (see Orders tab).`)
  }

  if (checking) return null                               // avoid a flash of the login page
  if (!user) return <LoginPage onLogin={setUser} />

  return (
    <div className="app">
      <header>
        <h1>
          Warehouse <span>Inventory</span>
        </h1>
        <nav>
          <button className={page === 'products' ? 'active' : ''} onClick={() => setPage('products')}>
            Products &amp; Stock
          </button>
          <button className={page === 'movements' ? 'active' : ''} onClick={() => setPage('movements')}>
            Movements
          </button>
          <button className={page === 'orders' ? 'active' : ''} onClick={() => setPage('orders')}>
            Orders {cart.length > 0 && <span className="badge">{cart.length}</span>}
          </button>
        </nav>
        <div className="user">
          <span className="avatar">{user.fullName[0]}</span>
          <span className="user-name">{user.fullName}</span>
          <button className="signout" onClick={signOut}>
            Sign out
          </button>
        </div>
      </header>

      {message && (
        <div className={message.isError ? 'toast error' : 'toast ok'} onClick={() => setMessage(null)}>
          {message.text}
        </div>
      )}

      <main>
        {page === 'products' && (
          <ProductsPage
            product={product}
            setProduct={setProduct}
            addToCart={addToCart}
            notify={notify}
            showMovements={() => setPage('movements')}
          />
        )}
        {page === 'movements' && <MovementsPage product={product} setProduct={setProduct} notify={notify} />}
        {page === 'orders' && <OrdersPage cart={cart} setCart={setCart} notify={notify} />}
      </main>
    </div>
  )
}

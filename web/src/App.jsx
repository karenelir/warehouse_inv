import { useState } from 'react'
import ProductsPage from './ProductsPage.jsx'
import MovementsPage from './MovementsPage.jsx'
import OrdersPage from './OrdersPage.jsx'

export default function App() {
  const [page, setPage] = useState('products')
  const [staff, setStaff] = useState('Maya')            // who is using the app
  const [product, setProduct] = useState(null)          // product selected on the Products page
  const [cart, setCart] = useState([])                  // lines of the order being prepared
  const [message, setMessage] = useState(null)          // { text, isError }

  // Shows a green (ok) or red (error) banner at the top.
  function notify(text, isError = false) {
    setMessage({ text, isError })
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

  return (
    <div className="app">
      <header>
        <h1>Warehouse Inventory</h1>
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
        <label className="staff">
          Staff
          <input value={staff} onChange={e => setStaff(e.target.value)} maxLength={50} />
        </label>
      </header>

      {message && (
        <div className={message.isError ? 'banner error' : 'banner ok'} onClick={() => setMessage(null)}>
          {message.text}
        </div>
      )}

      <main>
        {page === 'products' && (
          <ProductsPage
            staff={staff}
            product={product}
            setProduct={setProduct}
            addToCart={addToCart}
            notify={notify}
            showMovements={() => setPage('movements')}
          />
        )}
        {page === 'movements' && <MovementsPage product={product} setProduct={setProduct} notify={notify} />}
        {page === 'orders' && <OrdersPage staff={staff} cart={cart} setCart={setCart} notify={notify} />}
      </main>
    </div>
  )
}

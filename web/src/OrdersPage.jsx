import { useEffect, useState } from 'react'
import { fetchData, postData } from './api.js'

export default function OrdersPage({ cart, setCart, notify }) {
  const [orders, setOrders] = useState([])
  const [customers, setCustomers] = useState([])
  const [customerId, setCustomerId] = useState('')
  const [status, setStatus] = useState('')
  const [openOrderId, setOpenOrderId] = useState(null)   // order whose lines are shown
  const [lines, setLines] = useState([])

  async function loadOrders() {
    try {
      setOrders(await fetchData('/orders?status=' + status))
    } catch (err) {
      notify(err.message, true)
    }
  }

  useEffect(() => {
    loadOrders()
  }, [status])

  useEffect(() => {
    fetchData('/customers').then(setCustomers).catch(err => notify(err.message, true))
  }, [])

  // Sends the whole order in one request: the API calls usp_CreateOrder,
  // which reserves every line or nothing.
  async function createOrder() {
    try {
      const result = await postData('/orders', {
        customerId: Number(customerId),
        lines: cart.map(l => ({ productId: l.productId, locationId: l.locationId, quantity: l.quantity })),
      })
      notify(result.message)
      setCart([])
      loadOrders()
    } catch (err) {
      notify(err.message, true)
    }
  }

  async function changeOrder(orderId, action) {
    try {
      const result = await postData(`/orders/${orderId}/${action}`)
      notify(result.message)
      loadOrders()
    } catch (err) {
      notify(err.message, true)
    }
  }

  async function toggleLines(orderId) {
    if (openOrderId === orderId) {
      setOpenOrderId(null)
      return
    }
    try {
      setLines(await fetchData(`/orders/${orderId}/lines`))
      setOpenOrderId(orderId)
    } catch (err) {
      notify(err.message, true)
    }
  }

  const cartTotal = cart.reduce((sum, l) => sum + l.quantity * l.unitPrice, 0)

  return (
    <div className="columns orders-layout">
      <section>
        <h2>New order</h2>
        {cart.length === 0 && (
          <p className="empty">
            No lines yet. On the Products page, select a product and press "Add" next to a location.
          </p>
        )}
        {cart.length > 0 && (
          <>
            <table>
              <thead>
                <tr>
                  <th>Product</th>
                  <th>Location</th>
                  <th className="num">Qty</th>
                  <th className="num">Amount</th>
                  <th></th>
                </tr>
              </thead>
              <tbody>
                {cart.map(l => (
                  <tr key={l.productId + '-' + l.locationId}>
                    <td>
                      {l.sku} - {l.name}
                    </td>
                    <td>{l.locationCode}</td>
                    <td className="num">{l.quantity}</td>
                    <td className="num">{(l.quantity * l.unitPrice).toFixed(2)}</td>
                    <td>
                      <button className="link" onClick={() => setCart(cart.filter(x => x !== l))}>
                        remove
                      </button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p>
              <strong>Total: {cartTotal.toFixed(2)}</strong>
            </p>
            <div className="toolbar">
              <select value={customerId} onChange={e => setCustomerId(e.target.value)}>
                <option value="">Customer...</option>
                {customers.map(c => (
                  <option key={c.customerId} value={c.customerId}>
                    {c.name}
                  </option>
                ))}
              </select>
              <button className="primary" disabled={!customerId} onClick={createOrder}>
                Create order &amp; reserve stock
              </button>
            </div>
          </>
        )}
      </section>

      <section>
        <h2>Orders</h2>
        <div className="toolbar">
          <select value={status} onChange={e => setStatus(e.target.value)}>
            <option value="">All statuses</option>
            <option value="RESERVED">RESERVED</option>
            <option value="SHIPPED">SHIPPED</option>
            <option value="CANCELLED">CANCELLED</option>
          </select>
          <button onClick={loadOrders}>Refresh</button>
          <span className="count">{orders.length} orders</span>
        </div>

        <div className="table-scroll">
        <table>
          <thead>
            <tr>
              <th>#</th>
              <th>Date</th>
              <th>Customer</th>
              <th className="num">Total</th>
              <th>Status</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            {orders.map(o => (
              <OrderRows
                key={o.orderId}
                order={o}
                isOpen={openOrderId === o.orderId}
                lines={lines}
                toggleLines={toggleLines}
                changeOrder={changeOrder}
              />
            ))}
          </tbody>
        </table>
        </div>
      </section>
    </div>
  )
}

// One order row, plus a second row with its lines when it is open.
function OrderRows({ order, isOpen, lines, toggleLines, changeOrder }) {
  return (
    <>
      <tr>
        <td>
          <button className="link" onClick={() => toggleLines(order.orderId)}>
            {order.orderId}
          </button>
        </td>
        <td>{new Date(order.orderDate).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })}</td>
        <td>{order.customerName}</td>
        <td className="num">{order.total.toFixed(2)}</td>
        <td>
          <span className={'tag ' + order.status.toLowerCase()}>{order.status}</span>
        </td>
        <td>
          {order.status === 'RESERVED' && (
            <>
              <button className="primary" onClick={() => changeOrder(order.orderId, 'ship')}>Ship</button>{' '}
              <button className="danger" onClick={() => changeOrder(order.orderId, 'cancel')}>Cancel</button>
            </>
          )}
        </td>
      </tr>
      {isOpen && (
        <tr className="details">
          <td colSpan="6">
            {lines.map(l => (
              <div key={l.sku + l.locationCode}>
                {l.quantity} x {l.sku} - {l.productName} from {l.locationCode} at {l.unitPrice.toFixed(2)}
              </div>
            ))}
            <div className="muted">
              Created by {order.createdBy}
              {order.cancelledBy && <> · Cancelled by {order.cancelledBy}</>}
            </div>
          </td>
        </tr>
      )}
    </>
  )
}

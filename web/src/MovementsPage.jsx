import { useEffect, useState } from 'react'
import { fetchData } from './api.js'

export default function MovementsPage({ product, setProduct, notify }) {
  const [movements, setMovements] = useState([])
  const [summary, setSummary] = useState([])
  const [type, setType] = useState('')

  async function loadMovements() {
    try {
      let path = '/movements?type=' + type
      if (product) path += '&productId=' + product.productId
      setMovements(await fetchData(path))
    } catch (err) {
      notify(err.message, true)
    }
  }

  // Reload the list when the filters change.
  useEffect(() => {
    loadMovements()
  }, [type, product?.productId])

  // The 30-day totals are loaded once when the page opens.
  useEffect(() => {
    fetchData('/movements/summary?days=30').then(setSummary).catch(err => notify(err.message, true))
  }, [])

  return (
    <section>
      <h2>Last 30 days</h2>
      <div className="tiles">
        {summary.map(s => (
          <div className={'tile ' + s.movementType.toLowerCase()} key={s.movementType}>
            <div className="tile-label">{s.movementType}</div>
            <div className="tile-value">{s.units.toLocaleString()} units</div>
            <div className="muted">{s.movements.toLocaleString()} movements</div>
          </div>
        ))}
      </div>

      <h2>Latest 50 movements</h2>
      <div className="toolbar">
        <select value={type} onChange={e => setType(e.target.value)}>
          <option value="">All types</option>
          <option value="RECEIVE">RECEIVE</option>
          <option value="PICK">PICK</option>
          <option value="TRANSFER">TRANSFER</option>
          <option value="ADJUST">ADJUST</option>
        </select>
        {product ? (
          <span className="tag">
            {product.sku} - {product.name}{' '}
            <button className="link" onClick={() => setProduct(null)}>
              show all products
            </button>
          </span>
        ) : (
          <span className="muted">All products (select one on the Products page to filter)</span>
        )}
        <button onClick={loadMovements}>Refresh</button>
      </div>

      <div className="table-scroll">
      <table>
        <thead>
          <tr>
            <th>Date</th>
            <th>Type</th>
            <th>Product</th>
            <th className="num">Qty</th>
            <th>From</th>
            <th>To</th>
            <th>Reference</th>
            <th>By</th>
          </tr>
        </thead>
        <tbody>
          {movements.map(m => (
            <tr key={m.movementId}>
              <td>{new Date(m.movementDate).toLocaleString()}</td>
              <td>
                <span className={'tag ' + m.movementType.toLowerCase()}>{m.movementType}</span>
              </td>
              <td>
                {m.sku} - {m.productName}
              </td>
              <td className="num">{signedQuantity(m)}</td>
              <td>{m.fromLocation}</td>
              <td>{m.toLocation}</td>
              <td>{m.reference}</td>
              <td>{m.performedBy}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {movements.length === 0 && <p className="empty">No movement found.</p>}
      </div>
    </section>
  )
}

// Stock coming in (only a "To" location) is shown green with +,
// stock going out (only a "From" location) red with -, a transfer stays neutral.
function signedQuantity(m) {
  if (m.toLocation && !m.fromLocation) return <span className="plus">+{m.quantity}</span>
  if (m.fromLocation && !m.toLocation) return <span className="minus">-{m.quantity}</span>
  return m.quantity
}

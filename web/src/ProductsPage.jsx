import { useEffect, useState } from 'react'
import { fetchData, postData } from './api.js'

export default function ProductsPage({ product, setProduct, addToCart, notify, showMovements }) {
  const [products, setProducts] = useState([])
  const [search, setSearch] = useState('')
  const [lowStockOnly, setLowStockOnly] = useState(false)
  const [stock, setStock] = useState([])          // stock rows of the selected product
  const [locations, setLocations] = useState([])  // all locations (for the dropdowns)

  // Calls the API and stores the JSON result; React then redraws the table.
  async function loadProducts() {
    try {
      const data = await fetchData(
        `/products?search=${encodeURIComponent(search)}&lowStockOnly=${lowStockOnly}`
      )
      setProducts(data)
    } catch (err) {
      notify(err.message, true)
    }
  }

  async function loadStock(productId) {
    try {
      setStock(await fetchData(`/products/${productId}/stock`))
    } catch (err) {
      notify(err.message, true)
    }
  }

  // Runs when the page opens and each time the "low stock" box changes.
  useEffect(() => {
    loadProducts()
  }, [lowStockOnly])

  // Runs once: the list of locations never changes.
  useEffect(() => {
    fetchData('/locations').then(setLocations).catch(err => notify(err.message, true))
  }, [])

  // Runs each time another product is selected.
  useEffect(() => {
    if (product) loadStock(product.productId)
  }, [product?.productId])

  // After a stock operation: show the message and reload both tables.
  async function runOperation(path, body) {
    try {
      const result = await postData(path, { ...body, productId: product.productId })
      notify(result.message)
      loadStock(product.productId)
      loadProducts()
    } catch (err) {
      notify(err.message, true)
    }
  }

  return (
    <div className="columns">
      <section>
        <form
          className="toolbar"
          onSubmit={e => {
            e.preventDefault()
            loadProducts()
          }}
        >
          <input placeholder="Search name or SKU..." value={search} onChange={e => setSearch(e.target.value)} />
          <button type="submit">Search</button>
          <label>
            <input type="checkbox" checked={lowStockOnly} onChange={e => setLowStockOnly(e.target.checked)} />
            Low stock only
          </label>
          <span className="count">{products.length} products</span>
        </form>

        <div className="table-scroll">
        <table>
          <thead>
            <tr>
              <th>SKU</th>
              <th>Name</th>
              <th>Category</th>
              <th className="num">Price</th>
              <th className="num">On hand</th>
              <th className="num">Reserved</th>
              <th className="num">Available</th>
            </tr>
          </thead>
          <tbody>
            {products.map(p => (
              <tr
                key={p.productId}
                className={product?.productId === p.productId ? 'selected clickable' : 'clickable'}
                onClick={() => setProduct(p)}
              >
                <td>{p.sku}</td>
                <td>{p.name}</td>
                <td>{p.category}</td>
                <td className="num">{p.unitPrice.toFixed(2)}</td>
                <td className="num">{p.onHand}</td>
                <td className="num">{p.reserved}</td>
                <td className="num">
                  {p.available}
                  {p.available < p.reorderLevel && <span className="tag low">low</span>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
        {products.length === 0 && <p className="empty">No product found.</p>}
        </div>
      </section>

      <section>
        {!product && <p className="empty">Select a product to see where it is stored.</p>}
        {product && (
          <>
            <h2>
              {product.sku} - {product.name}
            </h2>
            <p className="subtitle">
              {product.category} · {product.unitPrice.toFixed(2)} per unit · reorder below {product.reorderLevel} ·{' '}
              <button className="link" onClick={showMovements}>
                movement history
              </button>
            </p>

            <div className="table-scroll">
            <table>
              <thead>
                <tr>
                  <th>Location</th>
                  <th className="num">On hand</th>
                  <th className="num">Reserved</th>
                  <th className="num">Available</th>
                  <th>Order</th>
                </tr>
              </thead>
              <tbody>
                {stock.map(s => (
                  <StockLine key={s.locationId} row={s} product={product} addToCart={addToCart} />
                ))}
              </tbody>
            </table>
            </div>

            <ReceiveForm locations={locations} run={runOperation} />
            <TransferForm stock={stock} locations={locations} run={runOperation} />
            <AdjustForm stock={stock} run={runOperation} />
          </>
        )}
      </section>
    </div>
  )
}

// One stock row, with a small "add to order" control.
function StockLine({ row, product, addToCart }) {
  const [qty, setQty] = useState(1)

  return (
    <tr>
      <td>{row.locationCode}</td>
      <td className="num">{row.qtyOnHand}</td>
      <td className="num">{row.qtyReserved}</td>
      <td className="num">{row.available}</td>
      <td>
        <input type="number" className="qty" min="1" value={qty} onChange={e => setQty(e.target.value)} />
        <button
          onClick={() =>
            addToCart({
              productId: product.productId,
              sku: product.sku,
              name: product.name,
              unitPrice: product.unitPrice,
              locationId: row.locationId,
              locationCode: row.locationCode,
              quantity: Number(qty),
            })
          }
        >
          Add
        </button>
      </td>
    </tr>
  )
}

function ReceiveForm({ locations, run }) {
  const [locationId, setLocationId] = useState('')
  const [quantity, setQuantity] = useState('')
  const [reference, setReference] = useState('')

  function submit(e) {
    e.preventDefault()
    run('/stock/receive', { locationId: Number(locationId), quantity: Number(quantity), reference })
  }

  return (
    <form className="operation" onSubmit={submit}>
      <h3>Receive</h3>
      <select value={locationId} onChange={e => setLocationId(e.target.value)} required>
        <option value="">To location...</option>
        {locations.map(l => (
          <option key={l.locationId} value={l.locationId}>
            {l.code}
          </option>
        ))}
      </select>
      <input type="number" placeholder="Qty" value={quantity} onChange={e => setQuantity(e.target.value)} required />
      <input placeholder="Reference (PO...)" value={reference} onChange={e => setReference(e.target.value)} maxLength={40} />
      <button type="submit">Receive</button>
    </form>
  )
}

function TransferForm({ stock, locations, run }) {
  const [fromId, setFromId] = useState('')
  const [toId, setToId] = useState('')
  const [quantity, setQuantity] = useState('')

  function submit(e) {
    e.preventDefault()
    run('/stock/transfer', {
      fromLocationId: Number(fromId),
      toLocationId: Number(toId),
      quantity: Number(quantity),
    })
  }

  return (
    <form className="operation" onSubmit={submit}>
      <h3>Transfer</h3>
      <select value={fromId} onChange={e => setFromId(e.target.value)} required>
        <option value="">From...</option>
        {stock.map(s => (
          <option key={s.locationId} value={s.locationId}>
            {s.locationCode} ({s.available} avail.)
          </option>
        ))}
      </select>
      <select value={toId} onChange={e => setToId(e.target.value)} required>
        <option value="">To...</option>
        {locations.map(l => (
          <option key={l.locationId} value={l.locationId}>
            {l.code}
          </option>
        ))}
      </select>
      <input type="number" placeholder="Qty" value={quantity} onChange={e => setQuantity(e.target.value)} required />
      <button type="submit">Transfer</button>
    </form>
  )
}

function AdjustForm({ stock, run }) {
  const [locationId, setLocationId] = useState('')
  const [newQuantity, setNewQuantity] = useState('')
  const [reason, setReason] = useState('')

  function submit(e) {
    e.preventDefault()
    // Send back the RowVersion of the row as it was shown on screen. If
    // someone changed this stock in the meantime, the database refuses the
    // count (optimistic concurrency) and the page shows "Reload and count again".
    const row = stock.find(s => s.locationId === Number(locationId))
    run('/stock/adjust', {
      locationId: Number(locationId),
      newQuantity: Number(newQuantity),
      reason,
      rowVersion: row ? row.rowVersion : null,
    })
  }

  return (
    <form className="operation" onSubmit={submit}>
      <h3>Adjust (stock count)</h3>
      <select value={locationId} onChange={e => setLocationId(e.target.value)} required>
        <option value="">Location...</option>
        {stock.map(s => (
          <option key={s.locationId} value={s.locationId}>
            {s.locationCode} (now {s.qtyOnHand})
          </option>
        ))}
      </select>
      <input
        type="number"
        placeholder="Counted qty"
        value={newQuantity}
        onChange={e => setNewQuantity(e.target.value)}
        required
      />
      <input placeholder="Reason" value={reason} onChange={e => setReason(e.target.value)} maxLength={40} />
      <button type="submit">Adjust</button>
    </form>
  )
}

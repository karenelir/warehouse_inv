// All the communication between the front-end and the API is here.
// The API runs on localhost, port 5000 (see api/Properties/launchSettings.json).
const API_URL = 'http://localhost:5000/api'

// Reads the JSON answer. If the API answered with an error (status 400/401/500),
// throw it so the page can show the message.
async function readAnswer(response) {
  const data = await response.json()
  if (!response.ok) {
    throw new Error(data.message || 'The request failed.')
  }
  return data
}

// GET: ask the API for data. Asynchronous: the page stays usable while waiting.
// credentials: 'include' makes the browser send the login cookie with the request.
export async function fetchData(path) {
  const response = await fetch(API_URL + path, { credentials: 'include' })
  return readAnswer(response)
}

// POST: send data to the API as JSON.
export async function postData(path, body) {
  const response = await fetch(API_URL + path, {
    method: 'POST',
    credentials: 'include',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body ?? {}),
  })
  return readAnswer(response)
}

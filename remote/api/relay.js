import { relay } from '../server.js'

// Serve the UI as static assets. The Mac and browser connect to this function.
export default relay(process.env.PLAYER_KEY, process.env.WEB_KEY, { staticFiles: false })

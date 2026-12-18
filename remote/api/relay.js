import { relay } from '../server.js'

const host = process.env.VERCEL_PROJECT_PRODUCTION_URL
export default relay(process.env.PLAYER_KEY, process.env.WEB_KEY, {
  staticFiles: false,
  viewerKey: process.env.VIEW_KEY,
  upstream: process.env.VERCEL_ENV === 'production' && host ? 'wss://'+host+'/api/relay' : undefined
})

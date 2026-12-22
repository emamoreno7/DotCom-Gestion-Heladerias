import {UUID} from './pos-core.mjs';
// QR values are opaque ticket UUIDs, never URLs or instructions.
export function ticketScanValue(value){const s=typeof value==='string'?value.trim().toLowerCase():'';return UUID.test(s)?s:null}
export function stopCamera(stream){for(const track of stream?.getTracks?.()||[])track.stop()}
export function frameSize(width,height,max=960){if(!Number.isFinite(width)||!Number.isFinite(height)||width<=0||height<=0)return null;const scale=Math.min(1,max/Math.max(width,height));return {width:Math.max(1,Math.round(width*scale)),height:Math.max(1,Math.round(height*scale))}}

import 'server-only';
import {createNeonAuth} from '@neon/auth/next/server';
let instance;
export function getAuth(){
 const baseUrl=process.env.NEON_AUTH_BASE_URL,secret=process.env.NEON_AUTH_COOKIE_SECRET;
 if(!baseUrl||!secret||secret.length<32) throw new Error('Auth configuration missing');
 return instance??=createNeonAuth({baseUrl,cookies:{secret}});
}
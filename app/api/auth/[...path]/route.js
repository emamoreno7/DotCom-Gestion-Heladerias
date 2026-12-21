import {getAuth} from '../../../../lib/auth-server';
export const dynamic='force-dynamic';
export const runtime='nodejs';
export async function GET(...args){return getAuth().handler().GET(...args)}
export async function POST(...args){return getAuth().handler().POST(...args)}
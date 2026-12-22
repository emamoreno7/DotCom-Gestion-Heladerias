import 'server-only';
import pg from 'pg';
import {getAuth} from './auth-server';
import {uuid} from './pos-core.mjs';
let pool;
export class ApiError extends Error{constructor(status,message){super(message);this.status=status}}
export async function withActor(work){
 const {data,error}=await getAuth().getSession();
 if(error||!data?.user?.id)throw new ApiError(401,'Iniciá sesión');
 const actor=uuid(data.user.id);
 if(!process.env.DATABASE_URL)throw new ApiError(503,'Base no configurada');
 pool??=new pg.Pool({connectionString:process.env.DATABASE_URL,max:4,connectionTimeoutMillis:7000,idleTimeoutMillis:15000});
 const db=await pool.connect();
 try{
  await db.query('BEGIN');
  await db.query("SET LOCAL statement_timeout='12s'");
  await db.query('SET LOCAL ROLE chegelato_reader');
  await db.query("SELECT set_config('chegelato.actor_id',$1,true)",[actor]);
  const {rows}=await db.query("SELECT m.org_id,m.role,b.id AS branch_id,b.name AS branch_name,b.timezone FROM public.memberships m JOIN public.branches b ON b.org_id=m.org_id AND b.active WHERE m.user_id=$1 AND m.active ORDER BY m.org_id,b.id LIMIT 2",[actor]);
  if(rows.length!==1)throw new ApiError(403,'Tu usuario necesita acceso a una única heladería activa');
  const result=await work(db,{...rows[0],actor});
  await db.query('COMMIT');return result;
 }catch(e){try{await db.query('ROLLBACK')}catch{}throw e}finally{db.release()}
}

const { PGlite } = require('@electric-sql/pglite');
const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const assert = require('node:assert/strict');
(async()=>{
 const db=new PGlite();
 await db.exec(`create role anon; create role authenticated;
 create schema auth; create schema rex_private;
 create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
 create table rex_private.players(id uuid primary key);
 create table rex_private.testers(id uuid primary key);
 create table rex_private.runs(id uuid primary key,player_id uuid,score integer,finished_at timestamptz,cancelled boolean not null default false);
 create function public.rex_profile() returns jsonb language sql as $$ select '{}'::jsonb $$;`);
 await db.exec(fs.readFileSync(require('node:path').join(__dirname,'../supabase/weapons-v116.sql'),'utf8'));
 // Migration is repeatable without replacing player inventories.
 await db.exec(fs.readFileSync(require('node:path').join(__dirname,'../supabase/weapons-v116.sql'),'utf8'));
 await db.exec(fs.readFileSync(require('node:path').join(__dirname,'../supabase/weapons-v117.sql'),'utf8'));
 await db.exec(fs.readFileSync(require('node:path').join(__dirname,'../supabase/weapons-v117.sql'),'utf8'));
 const a=randomUUID(),b=randomUUID(),tester=randomUUID();
 await db.query('insert into rex_private.players values ($1),($2),($3)',[a,b,tester]);
 const setUser=async id=>{await db.query("select set_config('request.jwt.claim.sub',$1,false)",[id||'']);};
 async function rpc(action='status',args={}){
  const v=[action,args.request||randomUUID(),args.weapon??null,args.revision??null,args.local??null,args.run??null,args.ore??null,args.cores??null];
  return (await db.query('select public.rex_forge($1,$2,$3,$4,$5,$6,$7,$8) as data',v)).rows[0].data;
 }
 await assert.rejects(()=>rpc(),/Login required/);await setUser(a);
 let st=(await rpc()).state;assert.deepEqual(st,{ore:0,cores:0,levels:{fang:0},equipped:'fang',revision:0,import_open:true});
 let legacy={ore:1000,cores:50,levels:{fang:4,horn:6,core:2},equipped:'horn'},req=randomUUID();
 let migrated=await rpc('import',{request:req,revision:0,local:legacy});assert.equal(migrated.state.levels.horn,6);assert.equal(migrated.state.ore,1000);
 let replay=await rpc('import',{request:req,revision:0,local:legacy});assert.equal(replay.replayed,true);assert.deepEqual(replay.state,migrated.state);
 await assert.rejects(()=>rpc('import',{revision:1,local:legacy}),/already closed/);
 // Two devices read revision 1; only one mutation can use it.
 let s1=(await rpc()).state,s2=(await rpc()).state;
 let equip=await rpc('equip',{request:randomUUID(),revision:s1.revision,weapon:'core'});
 await assert.rejects(()=>rpc('equip',{revision:s2.revision,weapon:'fang'}),/FORGE_CONFLICT/);
 assert.equal((await rpc()).state.equipped,'core');
 // Retry the same enhancement cannot reroll or subtract materials a second time.
 req=randomUUID();let prev=(await rpc()).state;
 let upgrade=await rpc('upgrade',{request:req,weapon:'horn',revision:prev.revision});
 assert.equal(upgrade.chance,Math.round(100-6*90/49));assert.equal(upgrade.state.ore,prev.ore-50);assert.equal(upgrade.state.cores,prev.cores-1);
 replay=await rpc('upgrade',{request:req,weapon:'horn',revision:prev.revision});assert.equal(replay.success,upgrade.success);assert.deepEqual(replay.state,upgrade.state);
 await assert.rejects(()=>rpc('upgrade',{request:req,weapon:'fang',revision:prev.revision}),/different arguments/);
 // A replay returns current inventory, not an obsolete response snapshot.
 let after=await rpc('equip',{revision:upgrade.state.revision,weapon:'fang'});
 replay=await rpc('upgrade',{request:req,weapon:'horn',revision:prev.revision});assert.deepEqual(replay.state,after.state);
 // Another account cannot observe inventory or claim another player's run.
 await setUser(b);assert.equal((await rpc()).state.ore,0);
 const run=randomUUID();await db.query('insert into rex_private.runs values($1,$2,1800,now(),false)',[run,a]);
 await assert.rejects(()=>rpc('claim',{run,ore:9,cores:1}),/Settled owned run required/);
 await setUser(a);let before=(await rpc()).state;req=randomUUID();
 let claim=await rpc('claim',{request:req,run,ore:9,cores:1});assert.equal(claim.state.ore,before.ore+9);
 let repeatRun=await rpc('claim',{run,ore:9,cores:1});assert.equal(repeatRun.state.ore,claim.state.ore);
 await assert.rejects(()=>rpc('claim',{run,ore:999999,cores:1}),/exceeds/);
 const live=randomUUID();await db.query('insert into rex_private.runs values($1,$2,0,null,false)',[live,a]);
 await assert.rejects(()=>rpc('upgrade',{weapon:'fang',revision:claim.state.revision}),/Finish current run first/);
 await db.query('update rex_private.runs set cancelled=true where id=$1',[live]);
 // Check the actual database rates and both deterministic random branches.
 const rates=Array.from({length:50},(_,n)=>Math.round(100-n*90/49));let gotSuccess=false,gotFailure=false;
 for(let n=0;n<50;n++){
  await db.query('update rex_private.forge set ore=10000,cores=100,levels=$2 where player_id=$1',[a,{fang:n}]);
  let state=(await rpc()).state,out=await rpc('upgrade',{weapon:'fang',revision:state.revision});
  assert.equal(out.chance,rates[n]);assert.equal(out.state.levels.fang,n+(out.success?1:0));assert.equal(out.state.ore,10000-(8+n*7));
  gotSuccess ||= out.success;gotFailure ||= !out.success;
 }
 // Existing progression survives the cap migration unchanged.
 let preserved=(await rpc()).state;await db.exec(fs.readFileSync(require('node:path').join(__dirname,'../supabase/weapons-v117.sql'),'utf8'));assert.deepEqual((await rpc()).state,preserved);
 await db.query('update rex_private.forge set ore=1000,cores=100,levels=$2 where player_id=$1',[a,{fang:50}]);
 let maxed=(await rpc()).state;await assert.rejects(()=>rpc('upgrade',{weapon:'fang',revision:maxed.revision}),/maxed/);assert.deepEqual((await rpc()).state,maxed);
 // Force a known failure without changing the production function.
 for(let i=0;i<20&&!gotFailure;i++){
  await db.query('update rex_private.forge set ore=1000,cores=100,levels=$2 where player_id=$1',[a,{fang:49}]);
  let state=(await rpc()).state,out=await rpc('upgrade',{weapon:'fang',revision:state.revision});gotFailure ||= !out.success;
 }
 assert.equal(gotSuccess,true);assert.equal(gotFailure,true);
 await db.query('update rex_private.forge set ore=0,cores=0,levels=$2 where player_id=$1',[a,{fang:5}]);
 before=(await rpc()).state;await assert.rejects(()=>rpc('upgrade',{weapon:'fang',revision:before.revision}),/Not enough/);assert.deepEqual((await rpc()).state,before);
 await db.query('insert into rex_private.testers values($1)',[tester]);await setUser(tester);await assert.rejects(()=>rpc(),/Tester progression/);
 await setUser(a);await db.exec('set role authenticated');
 assert.equal((await rpc()).state.ore,0);
 await assert.rejects(()=>db.query('select * from rex_private.forge'),/permission denied/);
 await db.exec('reset role;set role anon');await assert.rejects(()=>rpc(),/permission denied/);
 await db.close();console.log('PASS: PostgreSQL migration x2, account scope, one-time import, device revision conflict, server rates, success/failure, no reroll/double-charge, current-state replay, run credit idempotency/bounds/ownership, active-run guards, tester isolation and role permissions');
})().catch(e=>{console.error(e);process.exit(1)});

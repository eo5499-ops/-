import { createClient } from "npm:@supabase/supabase-js@2";
const origin="https://eo5499-ops.github.io";
const home=origin+"/-/";
const headers={"Access-Control-Allow-Origin":origin,"Access-Control-Allow-Headers":"apikey, authorization, x-client-info, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Cache-Control":"no-store","Content-Type":"application/json","Vary":"Origin"};
function json(body: unknown,status=200){return new Response(JSON.stringify(body),{status,headers})}
const opts={auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}};
const generic="닉네임 또는 비밀번호를 확인하세요.";
Deno.serve(async(req)=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers});
 if(req.method!=="POST"||req.headers.get("origin")!==origin)return json({error:"Forbidden"},403);
 try{
  if(Number(req.headers.get("content-length")||0)>4096)return json({error:"Invalid request"},400);
  const raw=await req.text();if(raw.length>4096)return json({error:"Invalid request"},400);
  const body=JSON.parse(raw);
  const mode=body.mode,nick=typeof body.nickname==="string"?body.nickname.trim():"",pass=typeof body.password==="string"?body.password:"";
  const email=typeof body.email==="string"?body.email.trim().toLowerCase():"";
  if(mode==="admin_reset"){
    const token=(req.headers.get("authorization")||"").match(/^Bearer (.+)$/i)?.[1];
    const target=typeof body.target==="string"?body.target:"";
    if(!token||! /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(target))return json({error:"Invalid request"},400);
    const url=Deno.env.get("SUPABASE_URL")!,service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,anon=Deno.env.get("SUPABASE_ANON_KEY")!;
    const admin=createClient(url,service,opts);
    const caller=await admin.auth.getUser(token);
    if(caller.error||!caller.data.user)return json({error:"로그인이 필요합니다."},401);
    const user=createClient(url,anon,{...opts,global:{headers:{Authorization:"Bearer "+token}}});
    const gate=await user.rpc("rex_admin_reset_authorize",{p_target:target});
    if(gate.error||gate.data!==true)return json({error:"초기화 권한이 없거나 DB 설정이 필요합니다."},403);
    const alphabet="ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
    const bytes=crypto.getRandomValues(new Uint8Array(12));
    const password="Rex!"+Array.from(bytes,b=>alphabet[b%alphabet.length]).join("").slice(0,8);
    const found=await admin.auth.admin.getUserById(target);
    if(found.error||!found.data.user?.email)return json({error:"대상 계정의 로그인 정보를 찾을 수 없습니다."},400);
    const internalAlias=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}@rex-login\.example\.com$/i.test(found.data.user.email);
    const changed=await admin.auth.admin.updateUserById(target,internalAlias?{password,email_confirm:true}:{password});
    if(changed.error)return json({error:"비밀번호 초기화 실패: "+(changed.error.code||"auth_error")},400);
    const verifier=createClient(url,anon,opts);
    const checked=await verifier.auth.signInWithPassword({email:found.data.user.email,password});
    const verified=!checked.error&&checked.data.user?.id===target&&!!checked.data.session;
    if(checked.data.session)await verifier.auth.signOut({scope:"local"});
    return json({password,verified,warning:verified?null:"로그인 검증 실패: "+(checked.error?.code||"unknown")});
  }
  if(!["login","signup"].includes(mode)||[...nick].length<2||[...nick].length>20||/[\x00-\x1f\x7f]/.test(nick)||!pass||new TextEncoder().encode(pass).length>72)return json({error:"입력 내용을 확인하세요."},400);
  if(mode==="signup"&&(!/^[\p{L}\p{N}_-]+$/u.test(nick)||/^rex-/i.test(nick)||pass.length<8||email.length>254||(email&&!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))||email.endsWith("@rex-login.example.com")))return json({error:"닉네임은 한글·영문·숫자·_- 2~20자, 비밀번호는 8자 이상입니다."},400);
  const url=Deno.env.get("SUPABASE_URL")!, service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, anon=Deno.env.get("SUPABASE_ANON_KEY")!;
  if(!url||!service||!anon)return json({error:"서버 인증 설정이 필요합니다."},503);
  const admin=createClient(url,service,opts),auth=createClient(url,anon,opts);
  const gate=await admin.rpc("rex_auth_gate",{p_nick:nick,p_mode:mode});
  if(gate.error)return json({error:"닉네임 로그인 DB 설정이 필요합니다."},503);
  if(!gate.data)return json({error:"시도 횟수가 많아요. 5분 뒤 다시 시도하세요."},429);
  const lookup=await admin.rpc("rex_auth_lookup",{p_nick:nick});
  if(lookup.error)return json({error:"서버 설정 오류"},503);
  if(mode==="signup"){
    if(lookup.data)return json({error:"이미 사용 중인 닉네임입니다."},409);
    if(email){
      // Real-email accounts use Supabase's normal verification flow.
      // A nonce distinguishes a newly created Auth account from an obfuscated duplicate response.
      const nonce=crypto.randomUUID();
      const result=await auth.auth.signUp({email,password:pass,options:{emailRedirectTo:home,data:{rex_signup_nonce:nonce}}});
      if(result.error||!result.data.user)return json({error:"가입을 완료하지 못했습니다. 기존 계정 또는 이메일 설정을 확인하세요."},400);
      const uid=result.data.user.id;
      const check=await admin.auth.admin.getUserById(uid);
      if(check.error||check.data.user?.user_metadata?.rex_signup_nonce!==nonce)return json({message:"이메일을 확인하세요. 기존 계정은 이메일로 로그인할 수 있습니다."});
      const claim=await admin.rpc("rex_auth_claim",{p_uid:uid,p_nick:nick});
      if(claim.error)return json({message:"이메일 인증 후 이메일로 로그인하여 닉네임을 설정하세요."});
      if(result.data.session)return json({access_token:result.data.session.access_token,refresh_token:result.data.session.refresh_token});
      return json({message:"인증 메일을 확인한 뒤 닉네임으로 로그인하세요."});
    }
    // No email requested: random non-deliverable internal address, never shown to other players.
    const alias=crypto.randomUUID()+"@rex-login.example.com";
    const created=await admin.auth.admin.createUser({email:alias,password:pass,email_confirm:true});
    if(created.error||!created.data.user)return json({error:"가입을 완료하지 못했습니다."},400);
    const uid=created.data.user.id;
    const claim=await admin.rpc("rex_auth_claim",{p_uid:uid,p_nick:nick});
    if(claim.error){await admin.auth.admin.deleteUser(uid);return json({error:"닉네임을 등록하지 못했습니다. 다른 이름으로 시도하세요."},409)}
    const signed=await auth.auth.signInWithPassword({email:alias,password:pass});
    if(signed.error||!signed.data.session)return json({message:"가입 완료. 닉네임으로 로그인하세요."});
    return json({access_token:signed.data.session.access_token,refresh_token:signed.data.session.refresh_token});
  }
  // Never return the email. Even missing nicknames go through Auth with a dummy address.
  let actual="00000000-0000-4000-8000-000000000000@rex-login.example.com";
  if(lookup.data){const found=await admin.auth.admin.getUserById(lookup.data);if(!found.error&&found.data.user?.email)actual=found.data.user.email}
  const signed=await auth.auth.signInWithPassword({email:actual,password:pass});
  if(!lookup.data||signed.error||!signed.data.session||signed.data.user?.id!==lookup.data)return json({error:generic},401);
  return json({access_token:signed.data.session.access_token,refresh_token:signed.data.session.refresh_token});
 }catch{return json({error:"로그인 서버 연결에 실패했습니다."},503)}
});

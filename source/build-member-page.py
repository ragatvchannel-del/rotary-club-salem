import json,sys,os,hashlib,base64,re,datetime
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC
from cryptography.hazmat.primitives import hashes
src,out=sys.argv[1],sys.argv[2]
d=json.load(open(src))
S={"club":"Rotary Club of Salem Happy","fee":30000,"year":2026,"upi":"","tr":"Rtn. Sureshkumar","fees":{}};S.update(d.get("settings") or {})
mem=d.get("members",[]);pays=d.get("payments",[])
ITER=150000;salt=base64.b64encode(os.urandom(12)).decode()
nid=lambda v:re.sub(r"\s+","",str(v or "").strip().lower())
def nph(v):
  x=re.sub(r"\D","",str(v or ""));return x[-10:] if len(x)>10 else x
def feeY(y):
  f=(S.get("fees") or {});v=f.get(str(y),f.get(y,""))
  return float(v) if v not in ("",None) else float(S["fee"])
def feeOf(m,y):
  if m.get("fee") not in ("",None) and int(y)==int(S["year"]): return float(m["fee"])
  return feeY(y)
cy=int(S["year"]);ys=sorted({cy-1,cy,*[int(p["yr"]) for p in pays]});ys=[y for y in ys if y<=cy]
vch=d.get("vouchers",[]);projs=[]
for pj in sorted([x for x in d.get("projects",[]) if x.get("visible")],key=lambda x:str(x.get("date") or ""),reverse=True):
  items=sorted([{"date":v.get("date"),"pur":v.get("pur"),"cat":v.get("cat"),"amt":float(v.get("amt") or 0)} for v in vch if v.get("proj")==pj["id"]],key=lambda i:str(i["date"] or ""))
  projs.append({"name":pj.get("name"),"date":pj.get("date"),"total":sum(i["amt"] for i in items),"items":items})
recs={};skipped=[]
for m in mem:
  if m.get("active") is False: continue
  i,ph=nid(m.get("no")),nph(m.get("phone"))
  if not i or len(ph)!=10: skipped.append(m.get("name"));continue
  mp=[p for p in pays if p.get("mid")==m["id"]]
  rows=[]
  for y in ys:
    fee=feeOf(m,y);paid=sum(float(p.get("amt") or 0) for p in mp if int(p["yr"])==y)
    if paid>0 or y>=cy-1: rows.append({"y":y,"fee":fee,"paid":paid,"bal":max(0,fee-paid)})
  mp.sort(key=lambda p:(str(p.get("date") or ""),str(p.get("no") or "")),reverse=True)
  _dd=(S.get("dues") or {}).get(str(cy)) or (S.get("dues") or {}).get(cy) or ""
  st={"last":("-".join(reversed(_dd.split("-"))) if _dd else ""),"projects":projs,"club":(S.get("clubAura") or "Rotary Club of Salem Happy Aura") if m.get("club")=="aura" else S["club"],"name":m.get("name"),"no":m.get("no"),"rows":rows,"due":sum(r["bal"] for r in rows),"pays":[{k:p.get(k) for k in ("date","no","mode","amt","yr")} for p in mp[:15]]}
  key=PBKDF2HMAC(algorithm=hashes.SHA256(),length=32,salt=salt.encode(),iterations=ITER).derive((i+"|"+ph).encode())
  iv=os.urandom(12);ct=AESGCM(key).encrypt(iv,json.dumps(st,ensure_ascii=False).encode(),None)
  ix=hashlib.sha256((salt+"|"+i).encode()).hexdigest()
  recs[ix]={"iv":base64.b64encode(iv).decode(),"ct":base64.b64encode(ct).decode()}
now=datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=5,minutes=30))).strftime("%d-%m-%Y")
D={"club":S["club"]+" & Aura","upi":S.get("upi",""),"tr":S.get("tr",""),"updated":now if recs else "","salt":salt,"iter":ITER,"recs":recs}
html=open(os.path.join(os.path.dirname(__file__) or ".","member-page-template.html")).read()
qr=open(os.path.join(os.path.dirname(os.path.abspath(__file__)),"qr.min.js")).read()
html=html.replace("<script>var QRLIB</script>","<script>"+qr+"</script>").replace("__DATA__",json.dumps(D).replace("<","\\u003c"))
open(out,"w").write(html)
print("records",len(recs),"skipped (no member ID or 10-digit mobile):",skipped)

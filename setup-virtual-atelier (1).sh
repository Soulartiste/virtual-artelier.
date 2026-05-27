#!/usr/bin/env bash
set -e

echo ""
echo "╔══════════════════════════════════════════════════════╗"
echo "║        Virtual Atelier v2 — Full Setup               ║"
echo "╚══════════════════════════════════════════════════════╝"
echo ""

# ── 0. API Keys ───────────────────────────────────────────────
echo "A FREE Google Gemini API key is required for AI style analysis."
echo ""
echo "Get yours free in 1 minute:"
echo "  1. Go to https://aistudio.google.com/apikey"
echo "  2. Sign in with your Google account"
echo "  3. Click 'Create API Key'"
echo "  4. Copy and paste it below"
echo ""
while true; do
  read -rp "Paste your Gemini API key (AIza...): " GEMINI_KEY
  if [[ ${#GEMINI_KEY} -gt 10 ]]; then
    echo "✓ API key accepted"
    break
  else
    echo "⚠️  That looks too short. Please paste your full key."
  fi
done
echo ""
read -rp "Paste your OpenAI API key (sk-...) for try-on image generation: " OPENAI_KEY
echo ""

# ── 1. Node.js ────────────────────────────────────────────────
if ! command -v node &>/dev/null; then
  echo "⚙️  Installing Node.js 20..."
  curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
  sudo apt-get install -y nodejs
else
  echo "✓ Node.js $(node -v) found"
fi

# ── 2. Project folder ─────────────────────────────────────────
mkdir -p virtual-atelier/src
cd virtual-atelier
echo "✓ Project folder: $(pwd)"

# ── 3. .env ───────────────────────────────────────────────────
cat > .env << ENVFILE
GEMINI_API_KEY=${GEMINI_KEY}
OPENAI_API_KEY=${OPENAI_KEY}
ENVFILE
echo "✓ .env written"

# ── 4. package.json ───────────────────────────────────────────
# FIX: added "openai" to dependencies
cat > package.json << 'PKGJSON'
{
  "name": "virtual-atelier",
  "version": "2.0.0",
  "private": true,
  "type": "module",
  "scripts": {
    "dev": "concurrently \"node server.js\" \"vite --host 0.0.0.0 --port 5173\"",
    "build": "vite build",
    "server": "node server.js",
    "client": "vite --host 0.0.0.0 --port 5173"
  },
  "dependencies": {
    "react": "^18.3.1",
    "react-dom": "^18.3.1",
    "express": "^4.19.2",
    "cors": "^2.8.5",
    "node-fetch": "^3.3.2",
    "dotenv": "^16.4.5",
    "concurrently": "^8.2.2",
    "openai": "^4.56.0"
  },
  "devDependencies": {
    "@vitejs/plugin-react": "^4.3.1",
    "vite": "^5.4.2"
  }
}
PKGJSON

# ── 5. vite.config.js ─────────────────────────────────────────
cat > vite.config.js << 'VITECONF'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

export default defineConfig({
  plugins: [react()],
  server: {
    host: '0.0.0.0',
    port: 5173,
    proxy: {
      '/api': {
        target: 'http://localhost:3001',
        changeOrigin: true,
      }
    }
  }
})
VITECONF

# ── 6. server.js ──────────────────────────────────────────────
# FIX: all imports moved to top of file
# FIX: removed orphaned dead code block that appeared after the /api/tryon route
cat > server.js << 'SERVERJS'
import express from 'express'
import cors from 'cors'
import fetch from 'node-fetch'
import dotenv from 'dotenv'
import OpenAI from 'openai'
import fs from 'fs'
import path from 'path'

dotenv.config()

const app = express()
app.use(cors())
app.use(express.json({ limit: '30mb' }))

// ── /api/analyze — text style report (gemini-1.5-flash-latest) ──
app.post('/api/analyze', async (req, res) => {
  const apiKey = process.env.GEMINI_API_KEY
  if (!apiKey) return res.status(500).json({ error: { message: 'GEMINI_API_KEY not set in .env' } })

  try {
    const parts = []
    for (const msg of (req.body.messages || [])) {
      if (typeof msg.content === 'string') {
        parts.push({ text: msg.content })
      } else if (Array.isArray(msg.content)) {
        for (const block of msg.content) {
          if (block.type === 'text') parts.push({ text: block.text })
          else if (block.type === 'image') parts.push({ inlineData: { mimeType: block.source.media_type, data: block.source.data } })
        }
      }
    }

    const url = `https://generativelanguage.googleapis.com/v1beta/models/gemini-1.5-flash-latest:generateContent?key=${apiKey}`
    const response = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        contents: [{ parts }],
        generationConfig: { maxOutputTokens: 1500, temperature: 0.7 },
      }),
    })
    const data = await response.json()
    if (data.error) return res.status(500).json({ error: { message: data.error.message } })
    const text = data.candidates?.[0]?.content?.parts?.map(p => p.text || '').join('') || ''
    res.json({ content: [{ type: 'text', text }] })
  } catch (err) {
    res.status(500).json({ error: { message: err.message } })
  }
})

// ── /api/tryon — AI image generation via OpenAI gpt-image-1 ──
const openai = new OpenAI({ apiKey: process.env.OPENAI_API_KEY })

app.post('/api/tryon', async (req, res) => {
  try {
    const { photoBase64, outfitDescription } = req.body

    if (!photoBase64 || !outfitDescription) {
      return res.status(400).json({ error: { message: 'Missing photoBase64 or outfitDescription' } })
    }

    const base64Data = photoBase64.replace(/^data:image\/\w+;base64,/, '')
    const tempPath = path.join(process.cwd(), 'temp-user.jpg')
    fs.writeFileSync(tempPath, base64Data, 'base64')

    const result = await openai.images.edit({
      model: 'dall-e-2',
      image: fs.createReadStream(tempPath),
      prompt: `Keep the exact same person and face. Replace their clothing with: ${outfitDescription}. Photorealistic fashion photography.`,
      size: '1024x1024',
      n:1
    })

    fs.unlinkSync(tempPath)

    res.json({
      imageBase64: result.data[0].b64_json,
      imageMime: 'image/png',
    })
  } catch (err) {
    res.status(500).json({ error: { message: err.message } })
  }
})

app.get('/api/health', (_, res) => res.json({ ok: true }))

const PORT = 3001
app.listen(PORT, () => {
  console.log(`✓ Backend  → http://localhost:${PORT}`)
  console.log(`  Frontend → http://localhost:5173`)
})
SERVERJS

# ── 7. index.html ─────────────────────────────────────────────
cat > index.html << 'INDEXHTML'
<!DOCTYPE html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
    <meta name="theme-color" content="#080808" />
    <title>Virtual Atelier</title>
    <link rel="icon" type="image/svg+xml" href="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 100 100'><text y='.9em' font-size='90'>✦</text></svg>" />
    <style>html,body,#root{margin:0;padding:0;min-height:100vh;background:#080808;}</style>
  </head>
  <body>
    <div id="root"></div>
    <script type="module" src="/src/main.jsx"></script>
  </body>
</html>
INDEXHTML

# ── 8. src/main.jsx ───────────────────────────────────────────
cat > src/main.jsx << 'MAINJSX'
import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App.jsx'
ReactDOM.createRoot(document.getElementById('root')).render(
  <React.StrictMode><App /></React.StrictMode>
)
MAINJSX

# ── 9. src/App.jsx ────────────────────────────────────────────
cat > src/App.jsx << 'APPJSX'
import { useState, useRef, useCallback, useEffect } from "react";

/* ── Global Styles ── */
const GlobalStyle = () => (
  <style>{`
    @import url('https://fonts.googleapis.com/css2?family=Cormorant+Garamond:ital,wght@0,300;0,400;0,600;1,300;1,400&family=Outfit:wght@300;400;500;600&display=swap');
    *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }
    body { background: #080808; color: #EDE8DF; font-family: 'Outfit', sans-serif; -webkit-font-smoothing: antialiased; min-height: 100vh; }
    input, select, textarea, button { font-family: 'Outfit', sans-serif; outline: none; }
    ::-webkit-scrollbar { width: 3px; } ::-webkit-scrollbar-track { background: #111; } ::-webkit-scrollbar-thumb { background: #B8965A; border-radius: 2px; }
    @keyframes fadeUp { from { opacity: 0; transform: translateY(18px); } to { opacity: 1; transform: translateY(0); } }
    @keyframes spin { to { transform: rotate(360deg); } }
    @keyframes pulse { 0%,100%{opacity:1}50%{opacity:.4} }
    @keyframes shimmer { 0%{background-position:-200% center} 100%{background-position:200% center} }
    .fade-up { animation: fadeUp .5s ease both; }
    .d1{animation-delay:.07s}.d2{animation-delay:.14s}.d3{animation-delay:.21s}.d4{animation-delay:.28s}
  `}</style>
);

const T = {
  gold:"#B8965A", goldLight:"#D4B07A", cream:"#EDE8DF",
  bg:"#080808", surface:"#111", card:"#181818",
  border:"#282828", muted:"#666", error:"#C07070",
};

/* ── Atoms ── */
const GoldBtn = ({ children, onClick, disabled, style={}, variant="primary" }) => {
  const base = { display:"inline-flex", alignItems:"center", justifyContent:"center", gap:8, border:"none", borderRadius:2, fontWeight:500, fontSize:14, letterSpacing:"0.11em", textTransform:"uppercase", cursor:disabled?"not-allowed":"pointer", transition:"all .25s", opacity:disabled?.45:1 };
  const v = {
    primary:{ background:`linear-gradient(135deg,${T.gold},${T.goldLight})`, color:"#080808", padding:"14px 32px", boxShadow:`0 4px 20px ${T.gold}33` },
    ghost:{ background:"transparent", color:T.gold, border:`1px solid ${T.border}`, padding:"13px 28px" },
  };
  return <button onClick={disabled?undefined:onClick} style={{...base,...v[variant],...style}}
    onMouseEnter={e=>{if(!disabled&&variant==="primary")e.currentTarget.style.boxShadow=`0 6px 28px ${T.gold}55`;if(!disabled&&variant==="ghost")e.currentTarget.style.borderColor=T.gold;}}
    onMouseLeave={e=>{if(variant==="primary")e.currentTarget.style.boxShadow=`0 4px 20px ${T.gold}33`;if(variant==="ghost")e.currentTarget.style.borderColor=T.border;}}>
    {children}
  </button>;
};

const Card = ({children,style={},className=""}) => <div className={className} style={{background:T.card,border:`1px solid ${T.border}`,borderRadius:4,padding:24,...style}}>{children}</div>;
const Label = ({children}) => <label style={{display:"block",fontSize:11,fontWeight:500,letterSpacing:"0.1em",textTransform:"uppercase",color:T.muted,marginBottom:8}}>{children}</label>;
const Spinner = () => <div style={{width:20,height:20,border:`2px solid ${T.gold}33`,borderTopColor:T.gold,borderRadius:"50%",animation:"spin .8s linear infinite"}}/>;
const SectionTitle = ({children,sub}) => (
  <div style={{marginBottom:28}}>
    <h2 style={{fontFamily:"'Cormorant Garamond',serif",fontWeight:300,fontSize:30,color:T.cream,lineHeight:1.2}}>{children}</h2>
    {sub&&<p style={{marginTop:6,fontSize:14,color:T.muted,fontWeight:300}}>{sub}</p>}
  </div>
);
const StepDots = ({current,total}) => (
  <div style={{display:"flex",gap:5,alignItems:"center"}}>
    {Array.from({length:total}).map((_,i)=>(
      <div key={i} style={{width:i+1===current?18:6,height:6,borderRadius:3,background:i+1===current?T.gold:i+1<current?`${T.gold}55`:T.border,transition:"all .3s"}}/>
    ))}
  </div>
);
const PillSelect = ({options,value,onChange}) => (
  <div style={{display:"flex",flexWrap:"wrap",gap:8}}>
    {options.map(o=>(
      <button key={o.value} onClick={()=>onChange(o.value)}
        style={{padding:"8px 14px",borderRadius:2,fontSize:13,border:value===o.value?`1px solid ${T.gold}`:`1px solid ${T.border}`,background:value===o.value?`${T.gold}18`:"transparent",color:value===o.value?T.goldLight:T.muted,cursor:"pointer",transition:"all .2s"}}>
        {o.label}
      </button>
    ))}
  </div>
);

/* ── Catalog Data ── */
const CATALOG = [
  { id:1, name:"The Monaco",    emoji:"🤵", type:"business",    primaryColor:"#1B2A4A", accentColor:"#F5F0E8", fabric:"wool",   sleeve:"long",       collar:"collar",      bottom:"trousers",   occasion:"work",   desc:"Sharp navy wool suit. Commands every boardroom." },
  { id:2, name:"Sahara Drift",  emoji:"🌿", type:"casual_set",  primaryColor:"#C19A6B", accentColor:"#F5F0E8", fabric:"linen",  sleeve:"short",      collar:"none",        bottom:"wide_leg",   occasion:"casual", desc:"Breezy camel linen — effortless warm-weather ease." },
  { id:3, name:"Midnight Veil", emoji:"🌙", type:"formal",      primaryColor:"#111111", accentColor:"#B8965A", fabric:"satin",  sleeve:"sleeveless", collar:"off_shoulder",bottom:"none",       occasion:"party",  desc:"Floor-length black satin. Timeless evening drama." },
  { id:4, name:"Urban Edge",    emoji:"🏙️", type:"streetwear",  primaryColor:"#5A6A7A", accentColor:"#111111", fabric:"cotton", sleeve:"long",       collar:"hood",        bottom:"joggers",    occasion:"casual", desc:"Slate and black oversized streetwear set." },
  { id:5, name:"Garden Party",  emoji:"🌸", type:"dress",       primaryColor:"#D4A5A0", accentColor:"#F5F0E8", fabric:"lace",   sleeve:"short",      collar:"none",        bottom:"none",       occasion:"party",  desc:"Blush lace midi dress — romantic and refined." },
  { id:6, name:"Power Hour",    emoji:"💼", type:"smart_casual",primaryColor:"#6B2737", accentColor:"#1B2A4A", fabric:"wool",   sleeve:"long",       collar:"collar",      bottom:"trousers",   occasion:"work",   desc:"Burgundy blazer with navy trousers. Authoritative." },
  { id:7, name:"Coastal Ease",  emoji:"☀️", type:"casual_set",  primaryColor:"#F5F0E8", accentColor:"#87A385", fabric:"linen",  sleeve:"sleeveless", collar:"none",        bottom:"skirt_midi", occasion:"outdoor",desc:"Ivory and sage linen — made for sunlit afternoons." },
  { id:8, name:"Emerald Hour",  emoji:"✨", type:"formal",      primaryColor:"#2D4A3E", accentColor:"#B8965A", fabric:"velvet", sleeve:"long",       collar:"turtleneck",  bottom:"trousers",   occasion:"party",  desc:"Forest velvet with gold accents. Quietly luxurious." },
];

const COLOR_SWATCHES = [
  {name:"Noir",hex:"#111111"},{name:"Ivory",hex:"#F5F0E8"},{name:"Navy",hex:"#1B2A4A"},
  {name:"Slate",hex:"#5A6A7A"},{name:"Burgundy",hex:"#6B2737"},{name:"Forest",hex:"#2D4A3E"},
  {name:"Camel",hex:"#C19A6B"},{name:"Blush",hex:"#D4A5A0"},{name:"Cobalt",hex:"#1A4FAF"},
  {name:"Sage",hex:"#87A385"},{name:"Terracotta",hex:"#C06B4A"},{name:"Pearl",hex:"#E8E4DC"},
];

/* ── Step 1: Welcome ── */
const StepWelcome = ({onNext}) => (
  <div style={{display:"flex",flexDirection:"column",alignItems:"center",justifyContent:"center",minHeight:"100vh",padding:"40px 24px",textAlign:"center"}}>
    <div style={{position:"fixed",top:0,left:0,right:0,bottom:0,pointerEvents:"none",zIndex:0}}>
      <div style={{position:"absolute",top:"10%",left:"50%",transform:"translateX(-50%)",width:1,height:"80%",background:`linear-gradient(to bottom,transparent,${T.gold}18,transparent)`}}/>
    </div>
    <div style={{position:"relative",zIndex:1,maxWidth:440}}>
      <div className="fade-up" style={{marginBottom:14}}>
        <span style={{fontSize:11,letterSpacing:"0.22em",textTransform:"uppercase",color:T.gold,fontWeight:500}}>Virtual Atelier</span>
      </div>
      <h1 className="fade-up d1" style={{fontFamily:"'Cormorant Garamond',serif",fontWeight:300,fontSize:50,lineHeight:1.1,color:T.cream,marginBottom:20}}>
        Try It On<br/><em style={{color:T.gold}}>Before</em> It<br/>Exists
      </h1>
      <p className="fade-up d2" style={{fontSize:15,color:T.muted,lineHeight:1.75,marginBottom:36,fontWeight:300}}>
        Browse our catalog of ready-made designs or build your own from scratch.
        See exactly how it looks on <em>your</em> body — then send it straight to your tailor.
      </p>
      <div className="fade-up d3" style={{display:"grid",gridTemplateColumns:"1fr 1fr",gap:10,marginBottom:40,textAlign:"left"}}>
        {[["📸","Upload your photo"],["📏","Enter your measurements"],["👗","Pick or design an outfit"],["✨","See it on you & refine"]].map(([icon,text],i)=>(
          <div key={i} style={{display:"flex",alignItems:"center",gap:10,background:T.card,border:`1px solid ${T.border}`,borderRadius:2,padding:"12px 14px"}}>
            <span style={{fontSize:18}}>{icon}</span>
            <span style={{fontSize:13,color:T.cream,fontWeight:300}}>{text}</span>
          </div>
        ))}
      </div>
      <div className="fade-up d4">
        <GoldBtn onClick={onNext} style={{width:"100%",padding:"16px 32px"}}>Begin Session →</GoldBtn>
      </div>
    </div>
  </div>
);

/* ── Step 2: Photo ── */
const StepPhoto = ({photo,setPhoto,onNext,onBack}) => {
  const fileRef = useRef();
  const videoRef = useRef();
  const canvasRef = useRef();
  const [mode,setMode] = useState("upload");
  const [stream,setStream] = useState(null);
  const [cameraActive,setCameraActive] = useState(false);

  // FIX: handleFile now properly uses a FileReader, 'e' is defined,
  // and the function is self-contained with a proper closing brace.
  const handleFile = f => {
    if (!f) return;
    const reader = new FileReader();
    reader.onload = (e) => {
      const img = new Image();
      img.onload = () => {
        const canvas = document.createElement('canvas');
        const maxWidth = 1024;
        const scale = maxWidth / img.width;
        canvas.width = maxWidth;
        canvas.height = img.height * scale;
        canvas.getContext('2d').drawImage(img, 0, 0, canvas.width, canvas.height);
        setPhoto(canvas.toDataURL('image/jpeg', 0.8));
      };
      img.src = e.target.result;
    };
    reader.readAsDataURL(f);
  };

  const startCamera = async () => {
    try {
      const s = await navigator.mediaDevices.getUserMedia({video:{facingMode:"user"}});
      setStream(s); setCameraActive(true);
      setTimeout(() => { if (videoRef.current) videoRef.current.srcObject = s; }, 100);
    } catch {
      alert("Camera unavailable. Please upload a photo.");
    }
  };
  const stopCamera = () => {
    if (stream) stream.getTracks().forEach(t => t.stop());
    setStream(null); setCameraActive(false);
  };
  const capture = () => {
    const v = videoRef.current, c = canvasRef.current;
    if (!v || !c) return;
    c.width = v.videoWidth; c.height = v.videoHeight;
    c.getContext("2d").drawImage(v, 0, 0);
    setPhoto(c.toDataURL("image/jpeg", .9)); stopCamera();
  };
  useEffect(() => () => { if (stream) stream.getTracks().forEach(t => t.stop()); }, [stream]);

  return (
    <div style={{maxWidth:480,margin:"0 auto",padding:"40px 24px"}}>
      <SectionTitle sub="Full body shot against a plain background works best">Your Photo</SectionTitle>
      {photo?(
        <div className="fade-up">
          <div style={{position:"relative",borderRadius:4,overflow:"hidden",border:`1px solid ${T.gold}55`,marginBottom:14}}>
            <img src={photo} style={{width:"100%",display:"block",maxHeight:420,objectFit:"cover"}}/>
            <div style={{position:"absolute",inset:0,background:"linear-gradient(to top,#08080888,transparent)"}}/>
            <div style={{position:"absolute",bottom:14,left:14,fontSize:12,color:T.cream}}>✓ Photo ready</div>
          </div>
          <div style={{display:"flex",gap:10}}>
            <GoldBtn variant="ghost" onClick={()=>setPhoto(null)} style={{flex:1}}>Retake</GoldBtn>
            <GoldBtn onClick={onNext} style={{flex:2}}>Use This Photo →</GoldBtn>
          </div>
        </div>
      ):(
        <div className="fade-up">
          <div style={{display:"flex",marginBottom:18,border:`1px solid ${T.border}`,borderRadius:2,overflow:"hidden"}}>
            {["upload","camera"].map(m=>(
              <button key={m} onClick={()=>{setMode(m);stopCamera();}}
                style={{flex:1,padding:"11px 0",background:mode===m?T.gold:"transparent",color:mode===m?"#080808":T.muted,border:"none",fontSize:13,fontWeight:500,letterSpacing:"0.08em",textTransform:"uppercase",cursor:"pointer",transition:"all .2s"}}>
                {m==="upload"?"📁 Upload":"📷 Camera"}
              </button>
            ))}
          </div>
          {mode==="upload"?(
            <div onClick={()=>fileRef.current?.click()} onDrop={e=>{e.preventDefault();handleFile(e.dataTransfer.files[0]);}} onDragOver={e=>e.preventDefault()}
              style={{border:`1px dashed ${T.border}`,borderRadius:4,padding:"52px 24px",textAlign:"center",cursor:"pointer",marginBottom:20,transition:"border-color .2s"}}
              onMouseEnter={e=>e.currentTarget.style.borderColor=T.gold} onMouseLeave={e=>e.currentTarget.style.borderColor=T.border}>
              <div style={{fontSize:40,marginBottom:12}}>🖼️</div>
              <p style={{color:T.cream,marginBottom:6}}>Tap to upload or drag & drop</p>
              <p style={{color:T.muted,fontSize:13}}>JPG or PNG — full body preferred</p>
              <input ref={fileRef} type="file" accept="image/*" style={{display:"none"}} onChange={e=>handleFile(e.target.files[0])}/>
            </div>
          ):(
            <div style={{marginBottom:20}}>
              {cameraActive?(
                <div style={{borderRadius:4,overflow:"hidden",marginBottom:10,border:`1px solid ${T.border}`}}>
                  <video ref={videoRef} autoPlay playsInline muted style={{width:"100%",display:"block",maxHeight:340,objectFit:"cover"}}/>
                </div>
              ):(
                <div style={{border:`1px dashed ${T.border}`,borderRadius:4,padding:"52px 24px",textAlign:"center",marginBottom:10}}>
                  <div style={{fontSize:40,marginBottom:12}}>📷</div>
                  <p style={{color:T.muted,fontSize:13}}>Camera preview will appear here</p>
                </div>
              )}
              <canvas ref={canvasRef} style={{display:"none"}}/>
              {cameraActive?(
                <div style={{display:"flex",gap:10}}>
                  <GoldBtn variant="ghost" onClick={stopCamera} style={{flex:1}}>Cancel</GoldBtn>
                  <GoldBtn onClick={capture} style={{flex:2}}>📸 Capture</GoldBtn>
                </div>
              ):(
                <GoldBtn onClick={startCamera} style={{width:"100%"}}>Start Camera</GoldBtn>
              )}
            </div>
          )}
          <Card style={{padding:14}}>
            <p style={{fontSize:12,color:T.muted,lineHeight:1.65}}><span style={{color:T.gold}}>💡 </span>Stand against a plain wall, full body visible, front-facing, good lighting.</p>
          </Card>
        </div>
      )}
      <button onClick={onBack} style={{background:"none",border:"none",color:T.muted,fontSize:13,cursor:"pointer",marginTop:14}}>← Back</button>
    </div>
  );
};

/* ── Step 3: Measurements ── */
const FIELDS=[
  {key:"height",label:"Height",ph:"175",group:"body"},{key:"weight",label:"Weight",ph:"70",group:"body"},
  {key:"chest",label:"Chest / Bust",ph:"92",group:"upper"},{key:"shoulder",label:"Shoulder Width",ph:"42",group:"upper"},
  {key:"sleeve",label:"Sleeve Length",ph:"62",group:"upper"},{key:"neck",label:"Neck",ph:"38",group:"upper"},
  {key:"waist",label:"Waist",ph:"76",group:"lower"},{key:"hips",label:"Hips",ph:"98",group:"lower"},
  {key:"inseam",label:"Inseam",ph:"81",group:"lower"},
];
const MGROUPS=[{id:"body",label:"Body",icon:"🧍"},{id:"upper",label:"Upper Body",icon:"👕"},{id:"lower",label:"Lower Body",icon:"👖"}];

const StepMeasurements=({measurements,setMeasurements,onNext,onBack})=>{
  const [unit,setUnit]=useState(measurements.unit||"cm");
  const update=(k,v)=>setMeasurements(p=>({...p,[k]:v,unit}));
  const ready=["height","chest","waist","hips"].every(k=>measurements[k]?.trim());
  return(
    <div style={{maxWidth:480,margin:"0 auto",padding:"40px 24px"}}>
      <SectionTitle sub="Used to calibrate the virtual fit — be as accurate as possible">Your Measurements</SectionTitle>
      <div className="fade-up" style={{display:"flex",marginBottom:28,border:`1px solid ${T.border}`,borderRadius:2,overflow:"hidden",width:"fit-content"}}>
        {["cm","inches"].map(u=>(
          <button key={u} onClick={()=>setUnit(u)}
            style={{padding:"9px 20px",background:unit===u?T.gold:"transparent",color:unit===u?"#080808":T.muted,border:"none",fontSize:12,fontWeight:500,letterSpacing:"0.08em",textTransform:"uppercase",cursor:"pointer",transition:"all .2s"}}>
            {u}
          </button>
        ))}
      </div>
      {MGROUPS.map((g,gi)=>(
        <div key={g.id} className="fade-up" style={{animationDelay:`${gi*.08}s`,marginBottom:28}}>
          <div style={{display:"flex",alignItems:"center",gap:8,marginBottom:14}}>
            <span>{g.icon}</span>
            <span style={{fontSize:11,fontWeight:500,letterSpacing:"0.12em",textTransform:"uppercase",color:T.gold}}>{g.label}</span>
          </div>
          <div style={{display:"grid",gridTemplateColumns:"1fr 1fr",gap:12}}>
            {FIELDS.filter(f=>f.group===g.id).map(f=>(
              <div key={f.key}>
                <Label>{f.label}</Label>
                <div style={{position:"relative"}}>
                  <input type="number" value={measurements[f.key]||""} onChange={e=>update(f.key,e.target.value)} placeholder={f.ph}
                    style={{width:"100%",background:T.surface,border:`1px solid ${T.border}`,borderRadius:2,padding:"12px 44px 12px 14px",color:T.cream,fontSize:15,transition:"border-color .2s"}}
                    onFocus={e=>e.target.style.borderColor=T.gold} onBlur={e=>e.target.style.borderColor=T.border}/>
                  <span style={{position:"absolute",right:12,top:"50%",transform:"translateY(-50%)",fontSize:11,color:T.muted}}>{f.key==="weight"?"kg":unit}</span>
                </div>
              </div>
            ))}
          </div>
        </div>
      ))}
      <div className="fade-up d3" style={{marginBottom:28}}>
        <Label>Fit Preference</Label>
        <PillSelect value={measurements.fitPreference||"regular"} onChange={v=>setMeasurements(p=>({...p,fitPreference:v}))}
          options={[{value:"slim",label:"Slim"},{value:"regular",label:"Regular"},{value:"relaxed",label:"Relaxed"},{value:"oversized",label:"Oversized"}]}/>
      </div>
      <GoldBtn onClick={onNext} disabled={!ready} style={{width:"100%"}}>Continue →</GoldBtn>
      {!ready&&<p style={{fontSize:12,color:T.muted,textAlign:"center",marginTop:8}}>Height, chest, waist & hips required</p>}
      <button onClick={onBack} style={{background:"none",border:"none",color:T.muted,fontSize:13,cursor:"pointer",marginTop:14,display:"block"}}>← Back</button>
    </div>
  );
};

/* ── Step 4: Outfit Selection ── */
const StepOutfitSelect=({outfit,setOutfit,onNext,onBack})=>{
  const [tab,setTab]=useState("catalog");
  const [customOutfit,setCustomOutfit]=useState({...outfit});

  const selectCatalog=(item)=>{
    setOutfit({type:item.type,primaryColor:item.primaryColor,accentColor:item.accentColor,fabric:item.fabric,sleeve:item.sleeve,collar:item.collar,bottom:item.bottom,occasion:item.occasion,name:item.name,notes:""});
  };

  const update=(k,v)=>setCustomOutfit(p=>({...p,[k]:v}));

  const saveCustom=()=>{
    setOutfit({...customOutfit,name:"Custom Design"});
    onNext();
  };

  return(
    <div style={{maxWidth:540,margin:"0 auto",padding:"40px 24px"}}>
      <SectionTitle sub="Browse ready-made designs or build your own">Choose Your Outfit</SectionTitle>

      <div className="fade-up" style={{display:"flex",marginBottom:24,border:`1px solid ${T.border}`,borderRadius:2,overflow:"hidden"}}>
        {[["catalog","🏪 Ready-Made Catalog"],["custom","✏️ Design Custom"]].map(([t,label])=>(
          <button key={t} onClick={()=>setTab(t)}
            style={{flex:1,padding:"13px 0",background:tab===t?T.gold:"transparent",color:tab===t?"#080808":T.muted,border:"none",fontSize:13,fontWeight:500,letterSpacing:"0.06em",cursor:"pointer",transition:"all .2s"}}>
            {label}
          </button>
        ))}
      </div>

      {tab==="catalog"?(
        <div className="fade-up">
          <div style={{display:"grid",gridTemplateColumns:"1fr 1fr",gap:12,marginBottom:24}}>
            {CATALOG.map(item=>{
              const selected=outfit.name===item.name;
              return(
                <div key={item.id} onClick={()=>selectCatalog(item)}
                  style={{background:T.card,border:`1px solid ${selected?T.gold:T.border}`,borderRadius:4,padding:16,cursor:"pointer",transition:"all .2s",transform:selected?"scale(1.02)":"scale(1)",boxShadow:selected?`0 0 20px ${T.gold}22`:"none"}}
                  onMouseEnter={e=>{if(!selected)e.currentTarget.style.borderColor=T.border+"88";}}
                  onMouseLeave={e=>{if(!selected)e.currentTarget.style.borderColor=T.border;}}>
                  <div style={{height:5,borderRadius:2,marginBottom:12,background:item.accentColor?`linear-gradient(90deg,${item.primaryColor},${item.accentColor})`:item.primaryColor}}/>
                  <div style={{fontSize:24,marginBottom:8}}>{item.emoji}</div>
                  <div style={{fontFamily:"'Cormorant Garamond',serif",fontSize:17,color:T.cream,marginBottom:4}}>{item.name}</div>
                  <div style={{fontSize:11,color:T.muted,lineHeight:1.5,marginBottom:10}}>{item.desc}</div>
                  <div style={{display:"flex",gap:4,flexWrap:"wrap"}}>
                    {[item.fabric,item.type?.replace(/_/g," ")].map((tag,i)=>(
                      <span key={i} style={{fontSize:10,padding:"2px 7px",borderRadius:1,background:`${T.gold}15`,color:T.gold,textTransform:"capitalize",letterSpacing:"0.06em"}}>{tag}</span>
                    ))}
                  </div>
                  {selected&&<div style={{marginTop:10,fontSize:11,color:T.gold,letterSpacing:"0.08em"}}>✓ Selected</div>}
                </div>
              );
            })}
          </div>
          <GoldBtn onClick={onNext} disabled={!outfit.primaryColor} style={{width:"100%"}}>
            Try This On →
          </GoldBtn>
          {!outfit.primaryColor&&<p style={{fontSize:12,color:T.muted,textAlign:"center",marginTop:8}}>Select an outfit above</p>}
        </div>
      ):(
        <div className="fade-up">
          {[
            {label:"Outfit Style",key:"type",opts:[{value:"casual_set",label:"Casual Set"},{value:"business",label:"Business"},{value:"formal",label:"Formal"},{value:"dress",label:"Dress / Gown"},{value:"jumpsuit",label:"Jumpsuit"},{value:"streetwear",label:"Streetwear"},{value:"smart_casual",label:"Smart Casual"}]},
            {label:"Neckline",key:"collar",opts:[{value:"none",label:"V-Neck / None"},{value:"crew",label:"Crew Neck"},{value:"collar",label:"Collar"},{value:"turtleneck",label:"Turtleneck"},{value:"hood",label:"Hooded"},{value:"off_shoulder",label:"Off-Shoulder"}]},
            {label:"Sleeve",key:"sleeve",opts:[{value:"sleeveless",label:"Sleeveless"},{value:"short",label:"Short"},{value:"three_quarter",label:"¾ Sleeve"},{value:"long",label:"Long Sleeve"}]},
            {label:"Bottom",key:"bottom",opts:[{value:"trousers",label:"Trousers"},{value:"jeans",label:"Jeans"},{value:"skirt_midi",label:"Midi Skirt"},{value:"skirt_mini",label:"Mini Skirt"},{value:"shorts",label:"Shorts"},{value:"wide_leg",label:"Wide-Leg"},{value:"none",label:"N/A"}]},
            {label:"Fabric",key:"fabric",opts:[{value:"cotton",label:"Cotton"},{value:"linen",label:"Linen"},{value:"silk",label:"Silk"},{value:"wool",label:"Wool"},{value:"denim",label:"Denim"},{value:"velvet",label:"Velvet"},{value:"satin",label:"Satin"},{value:"lace",label:"Lace"},{value:"knit",label:"Knit"}]},
          ].map(({label,key,opts})=>(
            <div key={key} style={{marginBottom:22}}>
              <Label>{label}</Label>
              <PillSelect value={customOutfit[key]||""} onChange={v=>update(key,v)} options={opts}/>
            </div>
          ))}

          <div style={{marginBottom:22}}>
            <Label>Primary Color</Label>
            <div style={{display:"flex",flexWrap:"wrap",gap:10,marginBottom:8}}>
              {COLOR_SWATCHES.map(c=>(
                <button key={c.hex} onClick={()=>update("primaryColor",c.hex)} title={c.name}
                  style={{width:34,height:34,borderRadius:"50%",background:c.hex,border:customOutfit.primaryColor===c.hex?`3px solid ${T.gold}`:`2px solid ${T.border}`,cursor:"pointer",transition:"all .15s",transform:customOutfit.primaryColor===c.hex?"scale(1.18)":"scale(1)"}}/>
              ))}
            </div>
            {customOutfit.primaryColor&&(
              <div style={{display:"flex",alignItems:"center",gap:8,fontSize:12,color:T.muted}}>
                <span>{COLOR_SWATCHES.find(c=>c.hex===customOutfit.primaryColor)?.name||"Custom"}</span>
                <input type="color" value={customOutfit.primaryColor} onChange={e=>update("primaryColor",e.target.value)}
                  style={{width:24,height:24,border:"none",background:"none",cursor:"pointer",padding:0}}/>
                <span style={{fontSize:11}}>or pick custom</span>
              </div>
            )}
          </div>

          <div style={{marginBottom:22}}>
            <Label>Accent / Second Color</Label>
            <div style={{display:"flex",flexWrap:"wrap",gap:8}}>
              {COLOR_SWATCHES.map(c=>(
                <button key={c.hex} onClick={()=>update("accentColor",c.hex)} title={c.name}
                  style={{width:28,height:28,borderRadius:"50%",background:c.hex,border:customOutfit.accentColor===c.hex?`2px solid ${T.gold}`:`1px solid ${T.border}`,cursor:"pointer",transition:"all .15s"}}/>
              ))}
            </div>
          </div>

          <div style={{marginBottom:28}}>
            <Label>Design Notes</Label>
            <textarea value={customOutfit.notes||""} onChange={e=>update("notes",e.target.value)}
              placeholder="e.g. embroidered collar, raw hem, no buttons, pleated front, hidden pockets…" rows={3}
              style={{width:"100%",background:T.surface,border:`1px solid ${T.border}`,borderRadius:2,padding:"12px 14px",color:T.cream,fontSize:14,resize:"vertical",lineHeight:1.6}}
              onFocus={e=>e.target.style.borderColor=T.gold} onBlur={e=>e.target.style.borderColor=T.border}/>
          </div>

          <GoldBtn onClick={saveCustom} disabled={!customOutfit.type||!customOutfit.primaryColor} style={{width:"100%"}}>
            Try It On →
          </GoldBtn>
          {(!customOutfit.type||!customOutfit.primaryColor)&&<p style={{fontSize:12,color:T.muted,textAlign:"center",marginTop:8}}>Style and primary color required</p>}
        </div>
      )}

      <button onClick={onBack} style={{background:"none",border:"none",color:T.muted,fontSize:13,cursor:"pointer",marginTop:16,display:"block"}}>← Back</button>
    </div>
  );
};

/* ── Outfit description builder ── */
function buildOutfitDesc(outfit){
  const cn=COLOR_SWATCHES.find(c=>c.hex===outfit.primaryColor)?.name||outfit.primaryColor||"";
  const an=COLOR_SWATCHES.find(c=>c.hex===outfit.accentColor)?.name||"";
  return [
    outfit.name&&outfit.name!=="Custom Design"?`"${outfit.name}" outfit`:null,
    outfit.type&&`${outfit.type.replace(/_/g," ")} style`,
    cn&&`${cn} coloured`,
    an&&`with ${an} accents`,
    outfit.fabric&&`made from ${outfit.fabric}`,
    outfit.collar&&outfit.collar!=="none"&&`${outfit.collar.replace(/_/g," ")} neckline`,
    outfit.sleeve&&`${outfit.sleeve.replace(/_/g," ")} sleeves`,
    outfit.bottom&&outfit.bottom!=="none"&&`${outfit.bottom.replace(/_/g," ")} on the bottom`,
    outfit.occasion&&`suitable for ${outfit.occasion}`,
    outfit.notes&&`Special details: ${outfit.notes}`,
  ].filter(Boolean).join(", ");
}

/* ── Step 5: Virtual Try-On ── */
const StepTryOn=({photo,outfit,setOutfit,measurements,onNext,onBack})=>{
  const [localOutfit,setLocalOutfit]=useState({...outfit});
  const updateLocal=(k,v)=>setLocalOutfit(p=>({...p,[k]:v}));

  const [genImage,setGenImage]=useState(null);
  const [genMime,setGenMime]=useState("image/png");
  const [genLoading,setGenLoading]=useState(false);
  const [genError,setGenError]=useState("");
  const [showOriginal,setShowOriginal]=useState(false);

  const generate=useCallback(async(currentOutfit)=>{
    if(!photo){setGenError("No photo uploaded.");return;}
    setGenLoading(true);setGenError("");setGenImage(null);
    try{
      const photoBase64=photo.split(",")[1];
      const outfitDescription=buildOutfitDesc(currentOutfit||localOutfit);
      const res=await fetch("/api/tryon",{
        method:"POST",
        headers:{"Content-Type":"application/json"},
        body:JSON.stringify({photoBase64,outfitDescription}),
      });
      const data=await res.json();
      if(data.error)throw new Error(data.error.message);
      if(data.imageBase64){
        setGenImage(data.imageBase64);
        setGenMime(data.imageMime||"image/png");
      } else {
        setGenError(data.caption||"AI did not return an image. Try again.");
      }
    }catch(e){
      setGenError("Try-on failed: "+e.message);
    }finally{
      setGenLoading(false);
    }
  },[photo,localOutfit]);

  const confirm=()=>{setOutfit(localOutfit);onNext();};

  return(
    <div style={{maxWidth:540,margin:"0 auto",padding:"32px 24px 60px"}}>
      <SectionTitle sub="AI generates a real image of you wearing the outfit">Virtual Try-On</SectionTitle>

      <div style={{borderRadius:4,overflow:"hidden",border:`1px solid ${T.border}`,marginBottom:16,background:T.surface,minHeight:200,position:"relative"}}>
        {genLoading&&(
          <div style={{display:"flex",flexDirection:"column",alignItems:"center",justifyContent:"center",padding:"52px 24px",gap:14}}>
            <Spinner/>
            <p style={{color:T.cream,fontSize:14,textAlign:"center"}}>Generating your look…</p>
            <p style={{color:T.muted,fontSize:12,textAlign:"center"}}>This takes 10–20 seconds.</p>
            <div style={{display:"flex",gap:5,marginTop:4}}>
              {[0,1,2].map(i=><div key={i} style={{width:6,height:6,borderRadius:"50%",background:T.gold,animation:`pulse 1.2s ${i*.4}s ease-in-out infinite`}}/>)}
            </div>
          </div>
        )}

        {!genLoading&&genImage&&(
          <>
            <img
              src={showOriginal?photo:`data:${genMime};base64,${genImage}`}
              alt={showOriginal?"Your original photo":"You in the outfit"}
              style={{width:"100%",display:"block",maxHeight:500,objectFit:"cover",objectPosition:"top"}}
            />
            <div style={{position:"absolute",top:10,left:10,display:"flex",gap:6,flexWrap:"wrap"}}>
              {[localOutfit.name,localOutfit.fabric].filter(Boolean).map((tag,i)=>(
                <span key={i} style={{fontSize:10,padding:"3px 8px",background:"#08080899",backdropFilter:"blur(8px)",borderRadius:1,color:T.cream,letterSpacing:"0.06em",textTransform:"capitalize",border:`1px solid ${T.border}`}}>{tag}</span>
              ))}
            </div>
            <button onMouseDown={()=>setShowOriginal(true)} onMouseUp={()=>setShowOriginal(false)} onMouseLeave={()=>setShowOriginal(false)} onTouchStart={()=>setShowOriginal(true)} onTouchEnd={()=>setShowOriginal(false)}
              style={{position:"absolute",top:10,right:10,background:"#08080899",backdropFilter:"blur(8px)",border:`1px solid ${T.border}`,borderRadius:2,padding:"6px 12px",color:T.cream,fontSize:11,cursor:"pointer",letterSpacing:"0.05em",userSelect:"none"}}>
              {showOriginal?"Release to see outfit":"Hold to compare"}
            </button>
            <div style={{position:"absolute",bottom:10,left:10,display:"flex",gap:5}}>
              {[localOutfit.primaryColor,localOutfit.accentColor].filter(Boolean).map((c,i)=>(
                <div key={i} style={{width:16,height:16,borderRadius:2,background:c,border:`1px solid ${T.border}`}}/>
              ))}
            </div>
          </>
        )}

        {!genLoading&&!genImage&&!genError&&(
          <div style={{display:"flex",flexDirection:"column",alignItems:"center",justifyContent:"center",padding:"48px 24px",gap:14,textAlign:"center"}}>
            {photo&&<img src={photo} style={{width:"100%",maxHeight:220,objectFit:"cover",objectPosition:"top",borderRadius:2,marginBottom:8,opacity:.5}}/>}
            <p style={{color:T.muted,fontSize:13}}>Hit <strong style={{color:T.cream}}>Generate Try-On</strong> to see yourself in this outfit</p>
          </div>
        )}

        {!genLoading&&genError&&(
          <div style={{padding:24}}>
            <p style={{color:T.error,fontSize:13,marginBottom:12}}>{genError}</p>
            <GoldBtn variant="ghost" onClick={()=>generate(localOutfit)} style={{fontSize:12}}>Retry</GoldBtn>
          </div>
        )}
      </div>

      <GoldBtn onClick={()=>generate(localOutfit)} disabled={genLoading} style={{width:"100%",marginBottom:16}}>
        {genLoading?"Generating…":"✨ Generate Try-On"}
      </GoldBtn>

      <Card style={{marginBottom:16}}>
        <div style={{fontSize:11,fontWeight:500,letterSpacing:"0.12em",textTransform:"uppercase",color:T.gold,marginBottom:18}}>
          ✦ Adjust & Regenerate
        </div>

        <div style={{display:"grid",gridTemplateColumns:"1fr 1fr",gap:16,marginBottom:20}}>
          <div>
            <Label>Primary Colour</Label>
            <div style={{display:"flex",flexWrap:"wrap",gap:6}}>
              {COLOR_SWATCHES.map(c=>(
                <button key={c.hex} onClick={()=>updateLocal("primaryColor",c.hex)} title={c.name}
                  style={{width:24,height:24,borderRadius:"50%",background:c.hex,border:localOutfit.primaryColor===c.hex?`2px solid ${T.gold}`:`1px solid ${T.border}`,cursor:"pointer",transition:"all .15s",transform:localOutfit.primaryColor===c.hex?"scale(1.2)":"scale(1)"}}/>
              ))}
            </div>
          </div>
          <div>
            <Label>Accent Colour</Label>
            <div style={{display:"flex",flexWrap:"wrap",gap:6}}>
              {COLOR_SWATCHES.map(c=>(
                <button key={c.hex} onClick={()=>updateLocal("accentColor",c.hex)} title={c.name}
                  style={{width:24,height:24,borderRadius:"50%",background:c.hex,border:localOutfit.accentColor===c.hex?`2px solid ${T.gold}`:`1px solid ${T.border}`,cursor:"pointer",transition:"all .15s"}}/>
              ))}
            </div>
          </div>
        </div>

        <div style={{marginBottom:18}}>
          <Label>Sleeve Length</Label>
          <PillSelect value={localOutfit.sleeve||""} onChange={v=>updateLocal("sleeve",v)}
            options={[{value:"sleeveless",label:"Sleeveless"},{value:"short",label:"Short"},{value:"three_quarter",label:"¾ Sleeve"},{value:"long",label:"Long"}]}/>
        </div>
        <div style={{marginBottom:18}}>
          <Label>Neckline</Label>
          <PillSelect value={localOutfit.collar||""} onChange={v=>updateLocal("collar",v)}
            options={[{value:"none",label:"V-Neck"},{value:"crew",label:"Crew"},{value:"collar",label:"Collar"},{value:"turtleneck",label:"Turtleneck"},{value:"off_shoulder",label:"Off-Shoulder"}]}/>
        </div>
        <div>
          <Label>Tailoring Notes</Label>
          <textarea value={localOutfit.notes||""} onChange={e=>updateLocal("notes",e.target.value)}
            placeholder="e.g. no buttons, embroidered hem, belt detail, pockets…" rows={2}
            style={{width:"100%",background:T.surface,border:`1px solid ${T.border}`,borderRadius:2,padding:"10px 12px",color:T.cream,fontSize:13,resize:"none",lineHeight:1.6}}
            onFocus={e=>e.target.style.borderColor=T.gold} onBlur={e=>e.target.style.borderColor=T.border}/>
        </div>
        <p style={{fontSize:11,color:T.muted,marginTop:10}}>Make changes above then hit Generate Try-On again to see the updated look.</p>
      </Card>

      <GoldBtn onClick={confirm} style={{width:"100%",marginBottom:10}}>
        Get Full AI Style Report →
      </GoldBtn>
      <GoldBtn variant="ghost" onClick={onBack} style={{width:"100%",fontSize:13}}>← Change Outfit</GoldBtn>
    </div>
  );
};

/* ── Step 6: AI Analysis ── */
const StepResults=({photo,measurements,outfit,onBack,onRestart})=>{
  const [analysis,setAnalysis]=useState("");
  const [loading,setLoading]=useState(false);
  const [error,setError]=useState("");
  const [ran,setRan]=useState(false);

  const runAnalysis=useCallback(async()=>{
    setLoading(true);setError("");setRan(true);
    const colorName=COLOR_SWATCHES.find(c=>c.hex===outfit.primaryColor)?.name||outfit.primaryColor;
    const accentName=COLOR_SWATCHES.find(c=>c.hex===outfit.accentColor)?.name;
    const measureText=Object.entries(measurements).filter(([k,v])=>v&&k!=="unit"&&k!=="fitPreference").map(([k,v])=>`${k}: ${v}${measurements.unit||"cm"}`).join(", ");
    const outfitText=[
      outfit.name&&`Outfit: ${outfit.name}`,
      outfit.type&&`Style: ${outfit.type.replace(/_/g," ")}`,
      `Primary color: ${colorName}`,
      accentName&&`Accent color: ${accentName}`,
      outfit.fabric&&`Fabric: ${outfit.fabric}`,
      outfit.collar&&`Neckline: ${outfit.collar.replace(/_/g," ")}`,
      outfit.sleeve&&`Sleeve: ${outfit.sleeve.replace(/_/g," ")}`,
      outfit.bottom&&`Bottom: ${outfit.bottom.replace(/_/g," ")}`,
      measurements.fitPreference&&`Fit preference: ${measurements.fitPreference}`,
      outfit.notes&&`Special notes: ${outfit.notes}`,
    ].filter(Boolean).join("\n");

    const prompt=`You are an expert fashion stylist and master tailor. A client wants to virtually try on an outfit before it is made or bought.\n\n**Client Measurements:**\n${measureText}\n\n**Outfit Design:**\n${outfitText}\n\nProvide a detailed, personalised style analysis:\n\n## How It Will Look On You\nDescribe vividly how this outfit will look on their specific body — silhouette, drape, colour effect, overall impression.\n\n## Fit Assessment\nBased on their measurements, predict fit across chest, waist, hips, and length. Flag anything to watch.\n\n## Tailoring Recommendations\nSpecific alterations a tailor should make for their body. Be precise and practical.\n\n## Style Elevations\nAccessories, shoes, layering, or small tweaks that would make this outfit exceptional.\n\n## Final Verdict\nA warm, honest summary: does this outfit work for them? Would you recommend proceeding?\n\nBe specific, warm, and expert. Reference their actual measurements and choices throughout.`;

    try{
      const messages=photo
        ?[{role:"user",content:[{type:"image",source:{type:"base64",media_type:"image/jpeg",data:photo.split(",")[1]}},{type:"text",text:prompt}]}]
        :[{role:"user",content:prompt}];

      const res=await fetch("/api/analyze",{
        method:"POST",
        headers:{"Content-Type":"application/json"},
        body:JSON.stringify({messages}),
      });
      const data=await res.json();
      if(data.error)throw new Error(data.error.message);
      setAnalysis(data.content?.map(b=>b.text||"").join("\n")||"");
    }catch(e){
      setError("Analysis error: "+e.message);
    }finally{
      setLoading(false);
    }
  },[photo,measurements,outfit]);

  useEffect(()=>{if(!ran)runAnalysis();},[]);

  const sections=[];
  if(analysis){
    let cur=null;
    analysis.split("\n").filter(l=>l.trim()).forEach(line=>{
      if(line.startsWith("##")){
        if(cur)sections.push(cur);
        cur={title:line.replace(/^#+\s*/,""),items:[]};
      }else{
        const text=line.replace(/^[\*\-•]+\s*/,"").replace(/\*\*/g,"");
        if(cur)cur.items.push(text);
        else sections.push({title:null,items:[text]});
      }
    });
    if(cur)sections.push(cur);
  }
  const icons=["👤","✂️","🪡","✨","🎯"];

  return(
    <div style={{maxWidth:480,margin:"0 auto",padding:"40px 24px 80px"}}>
      <SectionTitle sub="Your personalised AI style & fit report">Style Report</SectionTitle>

      <Card style={{padding:0,overflow:"hidden",marginBottom:20}} className="fade-up">
        <div style={{height:5,background:outfit.accentColor?`linear-gradient(90deg,${outfit.primaryColor},${outfit.accentColor})`:outfit.primaryColor}}/>
        <div style={{display:"flex"}}>
          {photo&&(
            <div style={{width:"38%",flexShrink:0,position:"relative"}}>
              <img src={photo} style={{width:"100%",height:180,objectFit:"cover",objectPosition:"top",display:"block"}}/>
              <div style={{position:"absolute",inset:0,background:`linear-gradient(to right,transparent 55%,${T.card})`}}/>
            </div>
          )}
          <div style={{flex:1,padding:16}}>
            <div style={{fontSize:11,color:T.gold,letterSpacing:"0.1em",textTransform:"uppercase",marginBottom:10}}>Your Design</div>
            {[["Name",outfit.name],["Style",outfit.type?.replace(/_/g," ")],["Color",COLOR_SWATCHES.find(c=>c.hex===outfit.primaryColor)?.name||(outfit.accentColor?`+ ${COLOR_SWATCHES.find(c=>c.hex===outfit.accentColor)?.name||""}`:undefined)],["Fabric",outfit.fabric],["Sleeve",outfit.sleeve?.replace(/_/g," ")],["Neckline",outfit.collar?.replace(/_/g," ")]].filter(([,v])=>v).map(([k,v])=>(
              <div key={k} style={{display:"flex",gap:6,marginBottom:4}}>
                <span style={{fontSize:10,color:T.muted,width:52,flexShrink:0,fontWeight:500,letterSpacing:"0.05em",textTransform:"uppercase"}}>{k}</span>
                <span style={{fontSize:12,color:T.cream,textTransform:"capitalize"}}>{v}</span>
              </div>
            ))}
            <div style={{display:"flex",gap:5,marginTop:10}}>
              {[outfit.primaryColor,outfit.accentColor].filter(Boolean).map((c,i)=>(
                <div key={i} style={{width:18,height:18,borderRadius:2,background:c,border:`1px solid ${T.border}`}}/>
              ))}
            </div>
          </div>
        </div>
        {outfit.notes&&(
          <div style={{borderTop:`1px solid ${T.border}`,padding:"10px 16px"}}>
            <span style={{fontSize:11,color:T.muted}}>Notes: </span>
            <span style={{fontSize:12,color:T.cream,fontStyle:"italic"}}>{outfit.notes}</span>
          </div>
        )}
      </Card>

      <div style={{fontSize:11,fontWeight:500,letterSpacing:"0.14em",textTransform:"uppercase",color:T.gold,marginBottom:14}}>
        ✦ AI Style Analysis
      </div>

      {error&&(
        <Card style={{borderColor:`${T.error}44`,marginBottom:16}}>
          <p style={{color:T.error,fontSize:14,marginBottom:12}}>{error}</p>
          <GoldBtn variant="ghost" onClick={runAnalysis}>Retry</GoldBtn>
        </Card>
      )}

      {loading&&(
        <Card>
          <div style={{display:"flex",flexDirection:"column",alignItems:"center",gap:14,padding:"28px 0"}}>
            <Spinner/>
            <div style={{textAlign:"center"}}>
              <p style={{color:T.cream,marginBottom:4}}>Analysing your look…</p>
              <p style={{fontSize:13,color:T.muted}}>Reviewing photo, measurements & outfit design</p>
            </div>
            <div style={{display:"flex",gap:5}}>
              {[0,1,2].map(i=><div key={i} style={{width:6,height:6,borderRadius:"50%",background:T.gold,animation:`pulse 1.2s ${i*.4}s ease-in-out infinite`}}/>)}
            </div>
          </div>
        </Card>
      )}

      {!loading&&analysis&&(
        <div style={{display:"flex",flexDirection:"column",gap:12}}>
          {sections.map((sec,i)=>(
            <Card key={i} className="fade-up" style={{animationDelay:`${i*.07}s`}}>
              {sec.title&&(
                <div style={{display:"flex",alignItems:"center",gap:10,marginBottom:12,paddingBottom:12,borderBottom:`1px solid ${T.border}`}}>
                  <span style={{fontSize:18}}>{icons[i]||"✦"}</span>
                  <span style={{fontFamily:"'Cormorant Garamond',serif",fontSize:19,color:T.cream}}>{sec.title}</span>
                </div>
              )}
              {sec.items.map((item,j)=>(
                <p key={j} style={{fontSize:14,color:T.muted,lineHeight:1.75,marginBottom:j<sec.items.length-1?6:0}}>{item}</p>
              ))}
            </Card>
          ))}

          <Card style={{borderColor:`${T.gold}33`}}>
            <div style={{fontSize:11,color:T.gold,letterSpacing:"0.1em",textTransform:"uppercase",marginBottom:12}}>📋 Tailoring Brief</div>
            <div style={{fontSize:13,color:T.muted,lineHeight:1.8,fontFamily:"monospace"}}>
              {[`GARMENT: ${outfit.name||"Custom Design"}`,`STYLE: ${outfit.type?.replace(/_/g," ")||"—"}`,`FABRIC: ${outfit.fabric||"—"}`,`COLOUR: ${COLOR_SWATCHES.find(c=>c.hex===outfit.primaryColor)?.name||outfit.primaryColor}`,outfit.accentColor&&`ACCENT: ${COLOR_SWATCHES.find(c=>c.hex===outfit.accentColor)?.name||outfit.accentColor}`,`NECKLINE: ${outfit.collar?.replace(/_/g," ")||"—"}`,`SLEEVE: ${outfit.sleeve?.replace(/_/g," ")||"—"}`,`BOTTOM: ${outfit.bottom?.replace(/_/g," ")||"—"}`,`FIT: ${measurements.fitPreference||"regular"}`,`---`,`MEASUREMENTS (${measurements.unit||"cm"}):`,Object.entries(measurements).filter(([k,v])=>v&&!["unit","fitPreference"].includes(k)).map(([k,v])=>`  ${k.toUpperCase()}: ${v}${measurements.unit||"cm"}`).join("\n"),outfit.notes&&`---\nNOTES: ${outfit.notes}`].filter(Boolean).join("\n")}
            </div>
            <button onClick={()=>{
              const brief=`VIRTUAL ATELIER — TAILORING BRIEF\n${"─".repeat(40)}\n${[`GARMENT: ${outfit.name||"Custom Design"}`,`STYLE: ${outfit.type?.replace(/_/g," ")||"—"}`,`FABRIC: ${outfit.fabric||"—"}`,`COLOUR: ${COLOR_SWATCHES.find(c=>c.hex===outfit.primaryColor)?.name||outfit.primaryColor}`,outfit.accentColor&&`ACCENT: ${COLOR_SWATCHES.find(c=>c.hex===outfit.accentColor)?.name||outfit.accentColor}`,`NECKLINE: ${outfit.collar?.replace(/_/g," ")||"—"}`,`SLEEVE: ${outfit.sleeve?.replace(/_/g," ")||"—"}`,`BOTTOM: ${outfit.bottom?.replace(/_/g," ")||"—"}`,`FIT: ${measurements.fitPreference||"regular"}`,`${"─".repeat(40)}`,`MEASUREMENTS (${measurements.unit||"cm"}):`,Object.entries(measurements).filter(([k,v])=>v&&!["unit","fitPreference"].includes(k)).map(([k,v])=>`  ${k.toUpperCase()}: ${v}${measurements.unit||"cm"}`).join("\n"),outfit.notes&&`${"─".repeat(40)}\nSPECIAL NOTES: ${outfit.notes}`].filter(Boolean).join("\n")}`;
              navigator.clipboard?.writeText(brief).then(()=>alert("Tailoring brief copied to clipboard!")).catch(()=>alert("Copy this brief from the box above."));
            }}
              style={{marginTop:12,background:"none",border:`1px solid ${T.border}`,borderRadius:2,padding:"8px 16px",color:T.gold,fontSize:12,cursor:"pointer",letterSpacing:"0.08em",textTransform:"uppercase"}}>
              📋 Copy Brief
            </button>
          </Card>
        </div>
      )}

      {!loading&&analysis&&(
        <div style={{marginTop:24,display:"flex",flexDirection:"column",gap:10}}>
          <GoldBtn onClick={runAnalysis} variant="ghost" style={{width:"100%"}}>↻ Re-run Analysis</GoldBtn>
          <GoldBtn onClick={onBack} variant="ghost" style={{width:"100%"}}>← Adjust Try-On</GoldBtn>
          <GoldBtn onClick={onRestart} style={{width:"100%"}}>✦ Start New Session</GoldBtn>
        </div>
      )}
    </div>
  );
};

/* ── Header ── */
const Header=({step,total,onBack})=>(
  <div style={{position:"sticky",top:0,zIndex:50,background:`${T.bg}EE`,backdropFilter:"blur(12px)",borderBottom:`1px solid ${T.border}`,padding:"14px 24px",display:"flex",alignItems:"center",justifyContent:"space-between"}}>
    <span style={{fontFamily:"'Cormorant Garamond',serif",fontWeight:300,fontSize:18,color:T.gold,letterSpacing:"0.08em"}}>Atelier</span>
    {step>1&&step<=total&&<div style={{display:"flex",alignItems:"center",gap:10}}><StepDots current={step} total={total}/><span style={{fontSize:11,color:T.muted}}>{step}/{total}</span></div>}
    {step>1&&<button onClick={onBack} style={{background:"none",border:"none",color:T.muted,fontSize:14,cursor:"pointer"}}>←</button>}
  </div>
);

/* ── Root ── */
export default function App(){
  const [step,setStep]=useState(1);
  const [photo,setPhoto]=useState(null);
  const [measurements,setMeasurements]=useState({unit:"cm",fitPreference:"regular"});
  const [outfit,setOutfit]=useState({});
  const TOTAL=6;
  const next=()=>setStep(s=>Math.min(s+1,TOTAL));
  const back=()=>setStep(s=>Math.max(s-1,1));
  const restart=()=>{setStep(1);setPhoto(null);setMeasurements({unit:"cm",fitPreference:"regular"});setOutfit({});};
  const screens={
    1:<StepWelcome onNext={next}/>,
    2:<StepPhoto photo={photo} setPhoto={setPhoto} onNext={next} onBack={back}/>,
    3:<StepMeasurements measurements={measurements} setMeasurements={setMeasurements} onNext={next} onBack={back}/>,
    4:<StepOutfitSelect outfit={outfit} setOutfit={setOutfit} onNext={next} onBack={back}/>,
    5:<StepTryOn photo={photo} outfit={outfit} setOutfit={setOutfit} measurements={measurements} onNext={next} onBack={back}/>,
    6:<StepResults photo={photo} measurements={measurements} outfit={outfit} onBack={back} onRestart={restart}/>,
  };
  return(
    <div style={{minHeight:"100vh",background:T.bg}}>
      <GlobalStyle/>
      {step>1&&<Header step={step} total={TOTAL} onBack={back}/>}
      {screens[step]}
    </div>
  );
}
APPJSX

echo "✓ All source files written"
echo ""

# ── 10. Install dependencies ──────────────────────────────────
echo "⚙️  Installing dependencies..."
npm install

echo ""
echo "╔══════════════════════════════════════════════════════════╗"
echo "║  ✅  Virtual Atelier v2 is ready!                        ║"
echo "╠══════════════════════════════════════════════════════════╣"
echo "║                                                          ║"
echo "║  Start the app:                                          ║"
echo "║                                                          ║"
echo "║    cd virtual-atelier                                    ║"
echo "║    npm run dev                                           ║"
echo "║                                                          ║"
echo "║    → Frontend:  http://localhost:5173                    ║"
echo "║    → Backend:   http://localhost:3001                    ║"
echo "║                                                          ║"
echo "║  Style analysis  → Google Gemini 1.5 Flash (free tier)  ║"
echo "║  Try-on images   → OpenAI gpt-image-1                   ║"
echo "║                                                          ║"
echo "╚══════════════════════════════════════════════════════════╝"

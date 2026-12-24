// Dock TickerTape Beta — Windows settings
// Same groups/order/options as Mac v1.0 (Native/WebView), except all
// menu-bar items (removed per user; menu* values preserved only so a
// Mac settings file round-trips without losing them).
"use strict";
const $=id=>document.getElementById(id);
const fields={};let searchResults=[],searchCache={},searchSeq=0,currentPresetName=
  localStorage.getItem("docktickertape.currentPreset")||null;
function el(tag,cls,text){const e=document.createElement(tag);
  if(cls)e.className=cls;if(text!=null)e.textContent=text;return e;}
function unitText(u){return appLanguage==="ko"?(u==="sec"?"초":u==="spaces"?"칸":u):u;}
// [key,label,unit] numeric rows; checks/colors separate lists per group
const GROUPS=[
 {title:"Language",custom:"language"},
 {title:"Data Source (free sources only)",custom:"dataSource",
  nums:[["refreshInterval","Stock Refresh Interval (5-300, crypto is realtime)","sec"]]},
 {title:"Connection Diagnostics",custom:"diagnostics"},
 {title:"Source Text Colors",
  colors:[["srcLiveColor","Live Source Color"],["srcPollingColor","Polling Source Color"],
          ["srcWaitingColor","Waiting Source Color"],["srcStaleColor","Stale/Failed Source Color"]],
  custom:"resetSourceColors"},
 {title:"Presets (full settings)",custom:"presets"},
 {title:"Settings Transfer",custom:"transfer"},
 {title:"Layout Mode",selects:[["layoutMode",null,
   [["mixed","Default Mode"],["big","Large Text Mode"],["rows","Two-Line Mode"]]],
  ["tickerPosition","Ticker Position",
   [["bottom","Bottom"],["top","Top"]]]]},
 {title:"Scroll Speed (per loop, smaller = faster)",
  nums:[["speedLeft","Left Speed","sec"],["speedRow1","Right-Top Speed","sec"],["speedRow2","Right-Bottom Speed","sec"]]},
 {title:"Frame / Brightness",
  nums:[["heightAdjust","Height Adjust (vs Dock ±)","px"],["brightness","Brightness (0.2-2.0)",""]],
  colors:[["bgColor","Background Color"]],
  nums2:[["bgOpacity","Background Opacity (0-1)",""]]},
 {title:"Section Position (+down / -up)",
  nums:[["offsetLeft","Left Position","px"],["offsetRow1","Right-Top Position","px"],["offsetRow2","Right-Bottom Position","px"]]},
 {title:"Section Length (width per symbol)",
  nums:[["widthRow1","Right-Top Width/Symbol","px"],["widthRow2","Right-Bottom Width/Symbol","px"]]},
 {title:"Left Section",
  checks:[["logoLeft","Left Logo"],["srcLeft","Left Source"]],
  nums:[["logoSizeLeft","Left Logo Size","px"],["fontSizeLeft","Left Ticker Size (font)","px"],["gapLeft","Left Ticker Gap","px"]],
  custom:"leftLayout"},
 {title:"Right-Top Section",
  checks:[["logoRow1","Right-Top Logo"],["srcRow1","Right-Top Source"]],
  nums:[["logoSizeRow1","Right-Top Logo Size","px"],["fontSizeRow1","Right-Top Ticker Size (font)","px"],["gapRow1","Right-Top Ticker Gap","px"]]},
 {title:"Right-Bottom Section",
  checks:[["logoRow2","Right-Bottom Logo"],["srcRow2","Right-Bottom Source"]],
  nums:[["logoSizeRow2","Right-Bottom Logo Size","px"],["fontSizeRow2","Right-Bottom Ticker Size (font)","px"],["gapRow2","Right-Bottom Ticker Gap","px"]]},
 {title:"Volatility Alerts",
  checks:[["alertEnabled","Enable Alerts"]],
  nums:[["alertCooldown","Alert Cooldown (0=once per crossing)","sec"]]},
 {title:"Ticker Flash",
  nums:[["tickerFlashDuration","Ticker Blink Duration (0=keep, -1=off)","sec"],
        ["tickerUp","Ticker Surge Threshold + (1-30)","%"],
        ["tickerDown","Ticker Drop Threshold - (1-30)","%"],
        ["alertSpeed","Ticker Blink Speed (cycle)","sec"]],
  colors:[["flashUpColor","Surge (+) Ticker Flash Color"],["flashDownColor","Drop (-) Ticker Flash Color"]]},
 {title:"Alert Styles (toggle each)",
  checks:[["sectionFlash","Section Background Flash"],["borderGlowEnabled","Border Glow"],
          ["sectionFlashSmooth","Smooth Section Flash/Glow Alternation"],
          ["notifyEnabled","Windows Notification + Sound"]]},
 {title:"Badge",
  checks:[["badgeEnabled","Show Surge/Drop Badges"]],
  nums:[["badgeUp","Badge Surge Threshold + (1-30)","%"],["badgeDown","Badge Drop Threshold - (1-30)","%"]],
  checks2:[["badgeLeft","Left Section Badge"],["badgeRow1","Right-Top Section Badge"],["badgeRow2","Right-Bottom Section Badge"]],
  nums2:[["alertDuration","Badge Blink Duration (0=keep)","sec"],["badgeSpeed","Badge Blink Speed (cycle)","sec"]],
  colors:[["alertUpColor","Surge (+) Badge Background Color"],["alertDownColor","Drop (-) Badge Background Color"],
          ["badgeTextUp","Surge Badge Text Color"],["badgeTextDown","Drop Badge Text Color"]],
  nums3:[["badgeSize","Badge Font Size","px"],["badgeOpacity","Badge Opacity (0.1-1.0)",""]]},
 {title:"Idle Badge",
  checks:[["badgeIdleEnabled","Show Idle Badge (when no surge/drop badge)"]],
  custom:"idleText",
  checks2:[["badgeIdleBlinkEnabled","Enable Idle Badge Blink"]],
  nums:[["badgeIdleBlinkSpeed","Idle Badge Blink Speed (cycle)","sec"]],
  colors:[["badgeIdleColor","Idle Badge Background Color"],["badgeIdleTextColor","Idle Badge Text Color"]]},
 {title:"Badge Position by Section & Direction (x +right / y +down)",
  checks:[["badgePositionLinked","Link Surge/Drop Badge Positions"]],
  nums:[["badgeXLeftUp","Left Surge Badge X","px"],["badgeYLeftUp","Left Surge Badge Y","px"],
        ["badgeXLeftDown","Left Drop Badge X","px"],["badgeYLeftDown","Left Drop Badge Y","px"],
        ["badgeXRow1Up","Right-Top Surge Badge X","px"],["badgeYRow1Up","Right-Top Surge Badge Y","px"],
        ["badgeXRow1Down","Right-Top Drop Badge X","px"],["badgeYRow1Down","Right-Top Drop Badge Y","px"],
        ["badgeXRow2Up","Right-Bottom Surge Badge X","px"],["badgeYRow2Up","Right-Bottom Surge Badge Y","px"],
        ["badgeXRow2Down","Right-Bottom Drop Badge X","px"],["badgeYRow2Down","Right-Bottom Drop Badge Y","px"]]},
 {title:"Low-End Optimization",
  selects:[["optFrameRateLeft","Left Section Frame Rate",[[30,"30 fps"],[60,"60 fps"]]],
           ["optFrameRateRow1","Right-Top Section Frame Rate",[[30,"30 fps"],[60,"60 fps"]]],
           ["optFrameRateRow2","Right-Bottom Section Frame Rate",[[30,"30 fps"],[60,"60 fps"]]]],
  checks:[["optNoTextShadow","Remove Text Shadow"],
          ["optNoBrightnessFilter","Remove Brightness Filter"]],
  selects2:[["optSlowDomUpdate","Price Updates",[[true,"2/sec"],[false,"5/sec"]]]],
  checks2:[["optOpaqueBackground","Opaque Background (Less Compositing)"],
           ["optStopBadgeBlink","Stop Badge Blinking"]]}
];
function labelText(en){
  // Windows wording for the two Mac-specific labels
  if(en==="Height Adjust (vs Dock ±)")
    return appLanguage==="ko"?"높이 조절 (작업 표시줄 기준 ±)":"Height Adjust (vs Taskbar ±)";
  if(en==="Settings Transfer")
    return appLanguage==="ko"?"설정 이동 (다른 PC/맥)":"Settings Transfer (other PC/Mac)";
  return T(en);
}
function numRow(parent,key,label,unit){
  const row=el("div","row");row.dataset.key=key;
  row.appendChild(el("label",null,labelText(label)));
  const input=el("input","num");input.type="text";input.inputMode="decimal";
  input.addEventListener("input",()=>onBadgePosInput(key));
  if(typeof LIVE_KEYS!=="undefined"&&LIVE_KEYS.includes(key)){
    input.addEventListener("input",applyLiveOptions);
    input.addEventListener("change",applyLiveOptions);
  }
  row.appendChild(input);row.appendChild(el("span",null,unitText(unit)));
  parent.appendChild(row);fields[key]=input;
}
function checkRow(parent,key,label){
  // div (not label): clicking the text must NOT toggle the checkbox;
  // only clicking the box itself does (user-requested 2026-12-24).
  const wrap=el("div","check");
  const input=el("input");input.type="checkbox";
  if(key==="badgePositionLinked")input.addEventListener("change",toggleBadgePositionLink);
  if(typeof LIVE_KEYS!=="undefined"&&LIVE_KEYS.includes(key))
    input.addEventListener("change",applyLiveOptions);
  input.setAttribute("aria-label",labelText(label));
  wrap.appendChild(input);wrap.appendChild(el("span",null,labelText(label)));
  parent.appendChild(wrap);fields[key]=input;
}
function colorRow(parent,key,label){
  const row=el("div","row");
  row.appendChild(el("label",null,labelText(label)));
  const input=el("input");input.type="color";
  row.appendChild(input);parent.appendChild(row);fields[key]=input;
}
const LIVE_KEYS=["layoutMode","tickerPosition",
  "optFrameRateLeft","optFrameRateRow1","optFrameRateRow2",
  "optNoTextShadow","optNoBrightnessFilter","optSlowDomUpdate",
  "optOpaqueBackground","optStopBadgeBlink",
  // 배지 크기/투명도/깜빡임 속도는 입력 즉시 반영 (저장 버튼 불필요)
  "badgeSize","badgeOpacity","badgeSpeed","badgeIdleBlinkSpeed",
  "badgeIdleBlinkEnabled",
  // 구역 위치(왼쪽/오른쪽 위/오른쪽 아래)도 입력 즉시 반영
  "offsetLeft","offsetRow1","offsetRow2"];
function selectRow(parent,key,label,options){
  if(label)parent.appendChild(el("div",null,labelText(label)));
  const sel=el("select");
  options.forEach(([v,t])=>{const o=el("option",null,T(t));o.value=JSON.stringify(v);sel.appendChild(o);});
  if(LIVE_KEYS.includes(key))sel.addEventListener("change",applyLiveOptions);
  parent.appendChild(sel);fields[key]=sel;
}
async function applyLiveOptions(){
  // Mac과 동일: 레이아웃/저사양 항목은 저장 버튼 없이 즉시 저장+실시간 적용.
  // 다른 미저장 편집은 건드리지 않는다.
  const cfg=loadConfig();
  for(const k of LIVE_KEYS){
    const input=fields[k];if(!input)continue;
    if(input.type==="checkbox")cfg[k]=input.checked;
    else if(input.tagName==="SELECT")cfg[k]=JSON.parse(input.value);
    else{const v=parseFloat(String(input.value).trim());
      if(Number.isFinite(v))cfg[k]=v;} // 입력 중 빈 값은 건드리지 않는다
  }
  const clean=saveConfig(cfg);
  await emitLiveConfig(clean);
}
function buildUI(){
  const left=$("leftCol"),right=$("rightCol");
  left.innerHTML="";right.innerHTML="";
  for(const k of Object.keys(fields))delete fields[k];
  // left: search + symbol editors
  left.appendChild(el("h3",null,T("Search & Add Symbol")));
  const searchRow=el("div","row search-row");
  const sf=el("input");sf.id="searchField";sf.type="search";
  sf.placeholder=L("Search stocks / crypto (e.g. NVDA, Samsung, BTC, 비트코인)",
                   "주식/코인 검색 (예: NVDA, 삼성전자, BTC, 비트코인)");
  sf.addEventListener("keydown",e=>{if(e.key==="Enter")searchSymbols();});
  const sb=el("button",null,L("Search","검색"));sb.onclick=searchSymbols;
  const sec=el("select");sec.id="searchSection";
  [T("Left (Single Row)"),T("Right Top Row"),T("Right Bottom Row")]
    .forEach(t=>{const o=el("option",null,t);sec.appendChild(o);});
  sec.selectedIndex=2;
  searchRow.append(sf,sb,sec);left.appendChild(searchRow);
  const results=el("select");results.id="searchResults";results.size=8;
  results.addEventListener("dblclick",addSearchedSymbol);
  left.appendChild(results);
  const addRow=el("div","row");
  const addBtn=el("button",null,L("Add to Section","구역에 추가"));addBtn.onclick=addSearchedSymbol;
  const status=el("span","status");status.id="searchStatus";
  status.textContent=L("Search: Binance · Bybit · OKX · Upbit · Yahoo — all sources.",
                       "검색: Binance · Bybit · OKX · Upbit · Yahoo 전 소스에서 찾습니다.");
  addRow.append(addBtn,status);left.appendChild(addRow);
  const guide=el("div","guide",L(
    "One symbol per line:  EXCHANGE:SYMBOL | Name | LogoURL | Source\n(e.g. BINANCE:BTCUSDT.P | BTC.P | https://.../btc.png | binance)\nLogo/Source optional. Source: auto/binance/bybit/okx/upbit/yahoo",
    "한 줄에 종목 하나씩:  거래소:심볼 | 표시이름 | 로고URL | 소스\n(예: BINANCE:BTCUSDT.P | BTC.P | https://.../btc.png | binance)\n로고/소스는 선택. 소스: auto/binance/bybit/okx/upbit/yahoo"));
  left.appendChild(guide);
  for(const [key,title] of [["left","Left (Single Row)"],["row1","Right Top Row"],["row2","Right Bottom Row"]]){
    left.appendChild(el("h3",null,T(title)));
    const ta=el("textarea");ta.id="sym-"+key;ta.spellcheck=false;
    left.appendChild(ta);fields[key]=ta;
  }
  // right: option groups in Mac order
  for(const g of GROUPS){
    right.appendChild(el("h3",null,labelText(g.title)));
    const addNums=list=>(list||[]).forEach(([k,l,u])=>numRow(right,k,l,u));
    const addChecks=list=>(list||[]).forEach(([k,l])=>checkRow(right,k,l));
    const addColors=list=>(list||[]).forEach(([k,l])=>colorRow(right,k,l));
    const addSelects=list=>(list||[]).forEach(([k,l,o])=>selectRow(right,k,l,o));
    addSelects(g.selects);
    addChecks(g.checks);addNums(g.nums);addColors(g.colors);
    addSelects(g.selects2);
    addChecks(g.checks2);addNums(g.nums2);addNums(g.nums3);
    if(g.custom)buildCustom(right,g.custom);
  }
  // 후원/홈페이지 박스: 오른쪽 설정 항목들 맨 아래 (오른쪽 칸과 같이 스크롤).
  // 하단 고정 영역으로 두면 창 아래를 크게 차지해서 여기로 옮겼다.
  const supportBox=el("div","support-box");
  const qr=el("img","support-qr");qr.src="bmc_qr.png";qr.alt="Buy Me a Coffee QR";
  const supportMain=el("div","support-main");
  const supportTitle=el("h3",null,T("Support / Homepage"));supportTitle.id="supportTitle";
  const coffeeBtn=el("button",null,T("Support on Buy Me a Coffee"));coffeeBtn.id="coffeeBtn";
  coffeeBtn.onclick=()=>openExternal(BUY_ME_A_COFFEE_URL);
  const homeBtn=el("button",null,T("Homepage"));homeBtn.id="homeBtn";
  homeBtn.onclick=()=>openExternal(HOMEPAGE_URL);
  supportMain.append(supportTitle,coffeeBtn,
    el("div","support-url","https://buymeacoffee.com/vividiikim"),homeBtn);
  supportBox.append(qr,supportMain);
  right.appendChild(supportBox);
  $("appSub").textContent=appLanguage==="ko"?"Dock TickerTape Beta — 설정":"Dock TickerTape Beta — Settings";
  $("saveBtn").textContent=T("Save & Apply");
  $("resetBtn").textContent=T("Reset to Defaults");
  fillEditor();
}
function buildCustom(parent,kind){
  if(kind==="language"){
    const sel=el("select");sel.id="language";
    ["English","한국어"].forEach(t=>sel.appendChild(el("option",null,t)));
    parent.appendChild(sel);fields.language=sel;
  }else if(kind==="dataSource"){
    const sel=el("select");sel.id="dataSource";
    ["Auto (recommended)","Binance","Bybit","OKX","Upbit","Yahoo Finance"]
      .forEach(t=>sel.appendChild(el("option",null,t)));
    parent.appendChild(sel);fields.dataSource=sel;
  }else if(kind==="diagnostics"){
    const legend=el("div","legend",L(
      "Source text color changes by connection state. Customize it below.",
      "출처 글씨 색깔은 연결 상태에 따라 바뀌어요. 아래에서 직접 정할 수 있어요."));
    parent.appendChild(legend);
    const diag=el("div");diag.id="diagnostics";
    diag.textContent=localStorage.getItem("docktickertape.diagnostics")||L("Waiting for data…","데이터 대기 중…");
    parent.appendChild(diag);
  }else if(kind==="resetSourceColors"){
    const b=el("button",null,T("Reset Source Colors to Defaults"));
    b.onclick=()=>{setColor("srcLiveColor","#35d07f");setColor("srcPollingColor","#64b5f6");
      setColor("srcWaitingColor","#ffbe50c7");setColor("srcStaleColor","#ff6b6b");};
    parent.appendChild(b);
  }else if(kind==="presets"){
    const sel=el("select");sel.id="presetPopup";parent.appendChild(sel);
    const name=el("input");name.id="presetName";name.type="text";
    name.placeholder=L("Preset name","프리셋 이름");name.style.width="240px";
    const nameRow=el("div","row");nameRow.appendChild(name);parent.appendChild(nameRow);
    const r1=el("div","row");
    const b1=el("button",null,T("Save Preset"));b1.onclick=savePreset;
    const b2=el("button",null,T("Save to Current Preset"));b2.onclick=saveToCurrentPreset;
    r1.append(b1,b2);parent.appendChild(r1);
    const r2=el("div","row");
    const b3=el("button",null,T("Load Preset"));b3.onclick=loadPreset;
    const b4=el("button",null,T("Delete Preset"));b4.onclick=deletePreset;
    r2.append(b3,b4);parent.appendChild(r2);
    const st=el("div","status");st.id="presetStatus";parent.appendChild(st);
  }else if(kind==="transfer"){
    const row=el("div","row");
    const ex=el("button",null,T("Export Settings…"));ex.onclick=exportSettings;
    const im=el("button",null,T("Import Settings…"));im.onclick=()=>$("importFile").click();
    const file=el("input");file.type="file";file.id="importFile";
    file.accept=".json,application/json";file.style.display="none";
    file.addEventListener("change",importSettings);
    row.append(ex,im,file);parent.appendChild(row);
  }else if(kind==="leftLayout"){
    parent.appendChild(el("div",null,labelText("Left Layout")));
    const sel=el("select");sel.id="leftLayout";
    [T("Logo on top line"),T("Big logo (two lines)")].forEach(t=>sel.appendChild(el("option",null,t)));
    parent.appendChild(sel);fields.leftLayout=sel;
  }else if(kind==="idleText"){
    const row=el("div","row");
    row.appendChild(el("label",null,labelText("Idle Badge Text Content")));
    const input=el("input");input.type="text";input.style.width="180px";
    input.placeholder=L("Text shown when no surge/drop badge is active",
                        "급등/급락 배지가 없을 때 표시할 문구");
    row.appendChild(input);parent.appendChild(row);fields.badgeIdleText=input;
  }
}
function setColor(key,hex){
  const input=fields[key];if(!input)return;
  const h=safeColor(hex,"#000000");
  input.value=h.slice(0,7);
  input.dataset.alpha=h.length===9?h.slice(7):"";
}
function getColor(key){
  const input=fields[key];
  return input.value+(input.dataset.alpha||"");
}
function fillEditor(){
  const cfg=loadConfig();
  for(const [key,input] of Object.entries(fields)){
    if(key==="left"||key==="row1"||key==="row2"){input.value=lines(cfg[key]);continue;}
    if(key==="language"){input.selectedIndex=cfg.language==="ko"?1:0;continue;}
    if(key==="dataSource"){input.selectedIndex=
      ["auto","binance","bybit","okx","upbit","yahoo"].indexOf(cfg.dataSource);continue;}
    if(key==="leftLayout"){input.selectedIndex=cfg.leftLayout==="big"?1:0;continue;}
    if(key==="badgeIdleText"){input.value=cfg.badgeIdleText;continue;}
    if(input.tagName==="SELECT"){input.value=JSON.stringify(cfg[key]);continue;}
    if(input.type==="checkbox"){input.checked=!!cfg[key];continue;}
    if(input.type==="color"){setColor(key,cfg[key]);continue;}
    input.value=cfg[key];
  }
  refreshPresetPopup();
  toggleBadgePositionLink();
}
function currentEditorConfig(){
  const cfg=loadConfig(); // preserves menu* (transfer only) + presets like Mac
  const out=Object.assign({},cfg);
  out.left=parseSymbols(fields.left.value);
  out.row1=parseSymbols(fields.row1.value);
  out.row2=parseSymbols(fields.row2.value);
  for(const [key,input] of Object.entries(fields)){
    if(["left","row1","row2"].includes(key))continue;
    if(key==="language"){out.language=input.selectedIndex===1?"ko":"en";continue;}
    if(key==="dataSource"){out.dataSource=
      ["auto","binance","bybit","okx","upbit","yahoo"][input.selectedIndex]||"auto";continue;}
    if(key==="leftLayout"){out.leftLayout=input.selectedIndex===1?"big":"top";continue;}
    if(key==="badgeIdleText"){out.badgeIdleText=input.value.trim();continue;}
    if(input.tagName==="SELECT"){out[key]=JSON.parse(input.value);continue;}
    if(input.type==="checkbox"){out[key]=input.checked;continue;}
    if(input.type==="color"){out[key]=getColor(key);continue;}
    const v=parseFloat(String(input.value).trim());
    out[key]=Number.isFinite(v)?v:cfg[key];
  }
  // Mac rounding rules
  out.alertDuration=out.alertDuration<=0?0:Math.max(5,Math.round(out.alertDuration/5)*5);
  out.tickerFlashDuration=out.tickerFlashDuration<0?-1:
    (out.tickerFlashDuration===0?0:Math.max(5,Math.round(out.tickerFlashDuration/5)*5));
  if(out.badgePositionLinked){
    out.badgeXLeftDown=out.badgeXLeftUp;out.badgeYLeftDown=out.badgeYLeftUp;
    out.badgeXRow1Down=out.badgeXRow1Up;out.badgeYRow1Down=out.badgeYRow1Up;
    out.badgeXRow2Down=out.badgeXRow2Up;out.badgeYRow2Down=out.badgeYRow2Up;
  }
  out.presets=loadConfig().presets;
  return sanitizeConfig(out);
}
async function applySaved(cfg){
  const clean=saveConfig(cfg);appLanguage=clean.language;
  await emitConfigChanged(clean);emitTrayLabels();
}
async function saveEditor(){
  const scrollTop=$("rightCol").scrollTop;
  const prevLang=loadConfig().language;
  const cfg=currentEditorConfig();
  await applySaved(cfg);
  if(cfg.language!==prevLang){buildUI();$("rightCol").scrollTop=scrollTop;}
}
async function resetConfig(){
  const ok=confirm(L("Reset to defaults?\nSymbols and options will return to their defaults. Presets and language are kept.",
                     "기본값으로 리셋할까요?\n종목과 옵션이 기본값으로 돌아가요. 프리셋과 언어는 유지돼요."));
  if(!ok)return;
  const before=loadConfig();
  localStorage.removeItem(CONFIG_KEY);localStorage.removeItem(CONFIG_BAK_KEY);
  cachedConfig=null;
  let cfg=loadConfig();
  cfg.presets=before.presets;cfg.language=before.language;
  await applySaved(cfg);buildUI();
}
// badge position link: hide drop rows, mirror values (Mac behavior)
const BADGE_PAIRS=[["badgeXLeftUp","badgeXLeftDown"],["badgeYLeftUp","badgeYLeftDown"],
  ["badgeXRow1Up","badgeXRow1Down"],["badgeYRow1Up","badgeYRow1Down"],
  ["badgeXRow2Up","badgeXRow2Down"],["badgeYRow2Up","badgeYRow2Down"]];
function toggleBadgePositionLink(){
  if(!fields.badgePositionLinked)return;
  const linked=fields.badgePositionLinked.checked;
  for(const [up,down] of BADGE_PAIRS){
    if(!fields[up]||!fields[down])continue;
    if(linked)fields[down].value=fields[up].value;
    fields[down].disabled=linked;
    fields[down].closest(".row").style.display=linked?"none":"";
  }
}
function onBadgePosInput(key){
  if(!fields.badgePositionLinked||!fields.badgePositionLinked.checked)return;
  for(const [up,down] of BADGE_PAIRS){
    if(key===up){fields[down].value=fields[up].value;return;}
    if(key===down){fields[up].value=fields[down].value;return;}
  }
}
// ---- presets ----
function presetStatus(msg){const s=$("presetStatus");if(s)s.textContent=msg;}
function refreshPresetPopup(){
  const sel=$("presetPopup");if(!sel)return;
  const presets=loadConfig().presets;sel.innerHTML="";
  if(!presets.length){
    sel.appendChild(el("option",null,L("(No presets)","(프리셋 없음)")));
  }else{
    presets.forEach(p=>sel.appendChild(el("option",null,p.name)));
    const i=presets.findIndex(p=>p.name===currentPresetName);
    if(i>=0)sel.selectedIndex=i;
  }
}
function writePreset(name){
  const cfg=loadConfig();
  const snapshot=currentEditorConfig();snapshot.presets=[];
  const preset={name:name,left:snapshot.left,row1:snapshot.row1,row2:snapshot.row2,
                settings:JSON.stringify(snapshot)};
  const i=cfg.presets.findIndex(p=>p.name===name);
  if(i>=0)cfg.presets[i]=preset;else cfg.presets.push(preset);
  saveConfig(cfg);currentPresetName=name;
  localStorage.setItem("docktickertape.currentPreset",name);
  refreshPresetPopup();
  const sel=$("presetPopup");
  const idx=loadConfig().presets.findIndex(p=>p.name===name);
  if(sel&&idx>=0)sel.selectedIndex=idx;
  $("presetName").value=name;
  presetStatus(L("Saved preset: ","프리셋 저장했어요: ")+name);
}
function savePreset(){
  const name=$("presetName").value.trim();
  if(!name){presetStatus(L("Enter a preset name first.","프리셋 이름을 먼저 입력하세요."));return;}
  if(loadConfig().presets.some(p=>p.name===name)){
    const ok=confirm(L(`Overwrite preset?\nA preset named '${name}' already exists. Overwriting replaces its saved symbols and options.`,
                       `프리셋을 덮어쓸까요?\n'${name}' 프리셋이 이미 있어요. 덮어쓰면 저장된 종목과 옵션이 교체돼요.`));
    if(!ok){presetStatus(L("Preset overwrite cancelled: ","프리셋 덮어쓰기를 취소했어요: ")+name);return;}
  }
  writePreset(name);
}
function saveToCurrentPreset(){
  const presets=loadConfig().presets;
  if(currentPresetName&&presets.some(p=>p.name===currentPresetName)){
    writePreset(currentPresetName);return;
  }
  const i=$("presetPopup").selectedIndex;
  if(i<0||i>=presets.length){
    presetStatus(L("No preset selected to save to.","저장할 프리셋이 선택되지 않았어요."));return;
  }
  writePreset(presets[i].name);
}
async function loadPreset(){
  const presets=loadConfig().presets,i=$("presetPopup").selectedIndex;
  if(i<0||i>=presets.length){
    presetStatus(L("No preset to load.","불러올 프리셋이 없어요."));return;
  }
  const preset=presets[i];currentPresetName=preset.name;
  localStorage.setItem("docktickertape.currentPreset",preset.name);
  let restored=null;
  if(preset.settings){try{restored=sanitizeConfig(JSON.parse(preset.settings));}catch(e){}}
  if(restored){
    const prevLang=loadConfig().language;
    restored.presets=loadConfig().presets;
    await applySaved(restored);
    if(restored.language!==prevLang)buildUI();else fillEditor();
  }else{
    fields.left.value=lines(preset.left);
    fields.row1.value=lines(preset.row1);
    fields.row2.value=lines(preset.row2);
    await saveEditor();
  }
  $("presetName").value=preset.name;
  presetStatus(L("Loaded preset: ","프리셋 불러왔어요: ")+preset.name);
}
function deletePreset(){
  const cfg=loadConfig(),i=$("presetPopup").selectedIndex;
  if(i<0||i>=cfg.presets.length)return;
  const name=cfg.presets[i].name;
  cfg.presets.splice(i,1);
  if(currentPresetName===name){currentPresetName=null;
    localStorage.removeItem("docktickertape.currentPreset");}
  saveConfig(cfg);refreshPresetPopup();
  presetStatus(L("Deleted preset: ","프리셋 삭제했어요: ")+name);
}
// ---- export / import (Mac symbols.json compatible) ----
async function exportSettings(){
  await saveEditor();
  const text=JSON.stringify(loadConfig(),null,2);
  const a=document.createElement("a");
  a.href=URL.createObjectURL(new Blob([text],{type:"application/json"}));
  a.download="DockTickerTape-settings.json";a.click();
  setTimeout(()=>URL.revokeObjectURL(a.href),2000);
  presetStatus(L("Settings exported.","설정을 내보냈어요."));
}
async function importSettings(ev){
  const file=ev.target.files[0];ev.target.value="";
  if(!file)return;
  let cfg=null;
  try{cfg=tryParseConfig(await file.text());}catch(e){}
  if(!cfg){presetStatus(L("Import failed: not a settings file.","가져오기 실패: 설정 파일이 아니에요."));return;}
  const ok=confirm(L("Replace current settings?\nSymbols, options and presets will be replaced.",
                     "현재 설정을 가져온 설정으로 바꿀까요?\n종목·옵션·프리셋이 모두 교체돼요."));
  if(!ok)return;
  const prevLang=loadConfig().language;
  await applySaved(cfg);
  if(cfg.language!==prevLang)buildUI();else fillEditor();
  presetStatus(L("Settings imported.","설정을 가져왔어요."));
}
// ---- search & add (all sources, spot/perp separate, 10-min list cache) ----
async function fetchJSON(url,cacheKey){
  if(cacheKey){
    const hit=searchCache[cacheKey];
    if(hit&&Date.now()-hit.at<600000)return hit.obj;
    if(hit)delete searchCache[cacheKey];
    // 캐시 상한 16개 + 만료 정리 (Mac과 동일)
    for(const k of Object.keys(searchCache))
      if(Date.now()-searchCache[k].at>=600000)delete searchCache[k];
    while(Object.keys(searchCache).length>=16)
      delete searchCache[Object.keys(searchCache)[0]];
  }
  const r=await httpText(url);
  if(!r.text)return null;
  let obj=null;try{obj=JSON.parse(r.text);}catch(e){return null;}
  if(cacheKey)searchCache[cacheKey]={at:Date.now(),obj:obj};
  return obj;
}
async function searchSymbols(){
  const q=$("searchField").value.trim();if(!q)return;
  const mySeq=++searchSeq;
  $("searchStatus").textContent=L("Searching…","검색 중…");
  const needle=q.toUpperCase(),found=[];
  const jobs=[];
  jobs.push((async()=>{ // Yahoo
    const obj=await fetchJSON("https://query2.finance.yahoo.com/v1/finance/search?q="+
      encodeURIComponent(q)+"&quotesCount=12&newsCount=0");
    const quotes=(obj&&obj.quotes)||[];
    for(const quote of quotes){
      if(!quote.symbol)continue;
      const sym=quote.symbol,name=quote.shortname||quote.longname||sym;
      const exch=quote.exchange||"",type=quote.quoteType||"";
      let proName;
      if(["NMS","NGM","NCM"].includes(exch))proName="NASDAQ:"+sym;
      else if(exch==="NYQ")proName="NYSE:"+sym;
      else if(exch==="ASE"||exch==="PCX")proName="AMEX:"+sym;
      else if(exch==="KSC")proName="KRX:"+sym.replace(".KS","");
      else if(exch==="KOE")proName="KOSDAQ:"+sym.replace(".KQ","");
      else proName="YAHOO:"+sym;
      const title=sym.replace(".KS","").replace(".KQ","");
      found.push({line:`${proName} | ${title} |  | yahoo`,
                  display:`${name}  (${sym} · ${exch} · ${type})  (Yahoo)`});
    }
  })());
  const binanceList=(url,cacheKey,perp)=>jobs.push((async()=>{
    const obj=await fetchJSON(url,cacheKey);
    const syms=(obj&&obj.symbols)||[];let n=0;
    for(const e of syms){
      if(!e.symbol||!e.baseAsset||e.quoteAsset!=="USDT"||e.status!=="TRADING")continue;
      if(perp&&e.contractType!=="PERPETUAL")continue;
      if(!e.baseAsset.includes(needle)&&!e.symbol.includes(needle))continue;
      found.push(perp
        ?{line:`BINANCE:${e.symbol}.P | ${e.baseAsset}.P |  | binance`,
          display:`${e.baseAsset}/USDT 선물  (BINANCE:${e.symbol}.P)  (Binance)`}
        :{line:`BINANCE:${e.symbol} | ${e.baseAsset} |  | binance`,
          display:`${e.baseAsset}/USDT 현물  (BINANCE:${e.symbol})  (Binance)`});
      if(++n>=12)break;
    }
  })());
  binanceList("https://data-api.binance.vision/api/v3/exchangeInfo","binance",false);
  binanceList("https://fapi.binance.com/fapi/v1/exchangeInfo","binance-futures",true);
  jobs.push((async()=>{ // Upbit
    const markets=await fetchJSON("https://api.upbit.com/v1/market/all?isDetails=false","upbit");
    if(!Array.isArray(markets))return;let n=0;
    for(const m of markets){
      if(!m.market||!m.market.startsWith("KRW-"))continue;
      const ko=m.korean_name||"",en=m.english_name||"",coin=m.market.slice(4);
      if(!ko.includes(q)&&!en.toLowerCase().includes(q.toLowerCase())&&!coin.includes(needle))continue;
      found.push({line:`UPBIT:${coin}KRW | ${coin}/KRW |  | upbit`,
                  display:`${ko} ${coin}/KRW  (UPBIT:${coin}KRW)  (Upbit)`});
      if(++n>=12)break;
    }
  })());
  const bybitList=(category,cacheKey,perp)=>jobs.push((async()=>{
    const obj=await fetchJSON(
      `https://api.bybit.com/v5/market/instruments-info?category=${category}&limit=1000`,cacheKey);
    const list=(obj&&obj.result&&obj.result.list)||[];let n=0;
    for(const e of list){
      if(!e.symbol||!e.baseCoin||e.quoteCoin!=="USDT"||e.status!=="Trading")continue;
      if(!e.baseCoin.includes(needle)&&!e.symbol.includes(needle))continue;
      found.push(perp
        ?{line:`BYBIT:${e.symbol}.P | ${e.baseCoin}.P |  | bybit`,
          display:`${e.baseCoin}/USDT 선물  (BYBIT:${e.symbol}.P)  (Bybit)`}
        :{line:`BYBIT:${e.symbol} | ${e.baseCoin} |  | bybit`,
          display:`${e.baseCoin}/USDT 현물  (BYBIT:${e.symbol})  (Bybit)`});
      if(++n>=12)break;
    }
  })());
  bybitList("linear","bybit",true);
  bybitList("spot","bybit-spot",false);
  const okxList=(instType,cacheKey,perp)=>jobs.push((async()=>{
    const obj=await fetchJSON(`https://www.okx.com/api/v5/public/instruments?instType=${instType}`,cacheKey);
    const list=(obj&&obj.data)||[];let n=0;
    for(const e of list){
      if(!e.instId||e.state!=="live")continue;
      const parts=e.instId.split("-");
      if(perp){if(parts.length!==3||parts[1]!=="USDT"||parts[2]!=="SWAP")continue;}
      else if(parts.length!==2||parts[1]!=="USDT")continue;
      const base=parts[0];
      if(!base.includes(needle)&&!e.instId.includes(needle))continue;
      found.push(perp
        ?{line:`OKX:${base}USDT.P | ${base}.P |  | okx`,
          display:`${base}/USDT 스왑  (OKX:${e.instId})  (OKX)`}
        :{line:`OKX:${base}USDT | ${base} |  | okx`,
          display:`${base}/USDT 현물  (OKX:${e.instId})  (OKX)`});
      if(++n>=12)break;
    }
  })());
  okxList("SWAP","okx",true);
  okxList("SPOT","okx-spot",false);
  await Promise.all(jobs);
  if(mySeq!==searchSeq)return; // 늦게 도착한 옛 검색 결과는 버린다
  const seen=new Set();
  searchResults=found.filter(item=>{
    const parts=item.line.split("|").map(x=>x.trim());
    const key=(parts[0]||"")+"#"+(parts[3]||"");
    if(seen.has(key))return false;seen.add(key);return true;
  });
  const sel=$("searchResults");sel.innerHTML="";
  searchResults.forEach((item,i)=>{
    const o=el("option",null,item.display);o.value=i;sel.appendChild(o);
  });
  if(!searchResults.length){
    $("searchStatus").textContent=L("No results. Try another keyword, or add by text below.",
      "결과가 없어요. 다른 검색어로 해보거나 아래 텍스트로 추가하세요.");
  }else{
    sel.selectedIndex=0;
    $("searchStatus").textContent=L(`${searchResults.length} results. Select one and press Add.`,
      `${searchResults.length}개 결과. 선택 후 추가를 누르세요.`);
  }
}
async function addSearchedSymbol(){
  const sel=$("searchResults"),row=sel.selectedIndex;
  if(row<0||row>=searchResults.length){
    $("searchStatus").textContent=L("Select a search result first.","먼저 검색 결과를 선택하세요.");
    return;
  }
  const item=searchResults[row];
  const target=[fields.left,fields.row1,fields.row2][$("searchSection").selectedIndex];
  const proName=item.line.split("|")[0].trim();
  const parts=item.line.split("|").map(x=>x.trim());
  const srcKey=(parts[3]||"").toLowerCase();
  const existing=parseSymbols(target.value);
  if(existing.some(s=>s.proName.toUpperCase()===proName.toUpperCase()&&
      String(s.source||"").toLowerCase()===srcKey)){
    $("searchStatus").textContent=L("Already in that section: ","이미 그 구역에 있어요: ")+proName;
    return;
  }
  target.value=target.value?target.value+"\n"+item.line:item.line;
  const cfg=loadConfig();
  cfg.left=parseSymbols(fields.left.value);
  cfg.row1=parseSymbols(fields.row1.value);
  cfg.row2=parseSymbols(fields.row2.value);
  await applySaved(cfg);
  $("searchStatus").textContent=L("Added: ","추가했어요: ")+proName+
    L(" — applied immediately."," — 바로 반영됐어요.");
}
// ---- draggable column divider ----
// Left column width is remembered across Settings opens (this PC only;
// not part of the exported settings file). Double-click resets to the
// default 462px; arrow keys nudge it when the divider has focus.
const SPLITTER_KEY="docktickertape.settingsLeftWidth";
const SPLITTER_DEFAULT=462,SPLITTER_MIN_LEFT=320,SPLITTER_MIN_RIGHT=340;
function clampLeftWidth(px){
  const cols=$("columns"),splitter=$("colSplitter");
  if(!cols||!splitter)return SPLITTER_DEFAULT;
  const total=cols.clientWidth-splitter.offsetWidth;
  const max=Math.max(SPLITTER_MIN_LEFT,total-SPLITTER_MIN_RIGHT);
  return Math.min(max,Math.max(SPLITTER_MIN_LEFT,Math.round(px)));
}
function setLeftWidth(px,persist){
  const w=clampLeftWidth(px);
  $("leftCol").style.width=w+"px";
  if(persist)try{localStorage.setItem(SPLITTER_KEY,String(w));}catch(e){}
  return w;
}
function initSplitter(){
  const splitter=$("colSplitter");if(!splitter)return;
  const saved=parseFloat(localStorage.getItem(SPLITTER_KEY));
  setLeftWidth(Number.isFinite(saved)?saved:SPLITTER_DEFAULT,false);
  splitter.addEventListener("pointerdown",e=>{
    e.preventDefault();
    splitter.setPointerCapture(e.pointerId);
    document.body.classList.add("resizing-columns");
    const startX=e.clientX,startW=$("leftCol").offsetWidth;
    const move=ev=>setLeftWidth(startW+(ev.clientX-startX),false);
    const up=ev=>{
      splitter.removeEventListener("pointermove",move);
      splitter.removeEventListener("pointerup",up);
      splitter.removeEventListener("pointercancel",up);
      document.body.classList.remove("resizing-columns");
      setLeftWidth(startW+(ev.clientX-startX),true);
    };
    splitter.addEventListener("pointermove",move);
    splitter.addEventListener("pointerup",up);
    splitter.addEventListener("pointercancel",up);
  });
  splitter.addEventListener("dblclick",()=>setLeftWidth(SPLITTER_DEFAULT,true));
  splitter.addEventListener("keydown",e=>{
    const step=e.shiftKey?50:10;
    if(e.key==="ArrowLeft"){e.preventDefault();
      setLeftWidth($("leftCol").offsetWidth-step,true);}
    else if(e.key==="ArrowRight"){e.preventDefault();
      setLeftWidth($("leftCol").offsetWidth+step,true);}
  });
  // Keep both columns usable when the Settings window itself shrinks.
  window.addEventListener("resize",()=>
    setLeftWidth($("leftCol").offsetWidth,false));
}
// boot
appLanguage=loadConfig().language;
buildUI();emitTrayLabels();initSplitter();
$("saveBtn").onclick=saveEditor;
$("resetBtn").onclick=resetConfig;
function refreshDiagnostics(){
  const d=$("diagnostics");if(!d)return;
  const text=localStorage.getItem("docktickertape.diagnostics")||
    L("Waiting for data…","데이터 대기 중…");
  d.textContent=text;
  // 줄 수 기준 높이 예약: 숫자 변화로 아래 항목이 흔들리지 않게 (Mac과 동일)
  d.style.minHeight=Math.max(60,(text.split("\n").length+1)*15)+"px";
}
refreshDiagnostics();
setInterval(refreshDiagnostics,1000);

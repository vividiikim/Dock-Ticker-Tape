// Dock TickerTape Beta — Windows data engine
// Port of the Mac final Swift quote store: WebSocket (crypto, spot/perp
// separated) + polling + per-symbol fallback + watchdog + diagnostics.
// Render data is pushed to the ticker template via window.__extUpdates.
"use strict";
const Engine=(()=>{
  let cfg=null,quoteJobs=[],quoteStore={},quoteKeyError={},sourceDiag={};
  let lastDataAt=null,pendingQuotes={},pendingErrors={},flushTimer=null;
  let pollTimer=null,watchdogTimer=null,diagTimer=null;
  let refreshing=false,refreshStartedAt=0,dataSignature="",dataPageStartedAt=Date.now();
  let wsTasks={},wsRetry={},wsPingTimers={},wsReconnectTimers={};
  let wsGeneration=0,wsSignature="",wsSubscribedKeys=new Set(),bybitWSCache={};
  let pollGeneration=0,lastCoinFallbackAt=0,yahooNegativeCache={};

  function quoteJobsFor(c){
    const seen=new Set(),jobs=[];
    for(const sym of [...c.left,...c.row1,...c.row2]){
      const src=effectiveSource(sym,c),key=sym.proName+"|"+src;
      if(seen.has(key))continue;seen.add(key);
      jobs.push({symbol:sym,key:key,source:src,ticker:sourceTicker(sym,src),perp:isPerpSymbol(sym)});
    }
    return jobs;
  }
  function storeQuote(key,pro,price,pct,source,mode){
    if(!Number.isFinite(price)||!Number.isFinite(pct)||!source)return;
    const now=Date.now();
    const q={key:key,pro:pro,price:price,pct:pct,source:source,mode:mode,at:now};
    quoteStore[key]=q;delete quoteKeyError[key];
    const diag=sourceDiag[source]||(sourceDiag[source]={});
    diag.lastAt=now;
    if(mode==="live")diag.lastLiveAt=now;else diag.lastPollAt=now;
    lastDataAt=now;pendingQuotes[key]=q;delete pendingErrors[key];
    scheduleFlush();
  }
  function storeQuoteError(key,source){
    quoteKeyError[key]={source:source,at:Date.now()};
    if(!pendingQuotes[key])pendingErrors[key]=source;
    scheduleFlush();
  }
  function scheduleFlush(){
    if(flushTimer)return;
    flushTimer=setTimeout(()=>{
      flushTimer=null;
      const items=[];
      for(const [key,source] of Object.entries(pendingErrors))items.push({key:key,source:source,error:true});
      for(const q of Object.values(pendingQuotes))
        items.push({key:q.key,pro:q.pro,price:q.price,pct:q.pct,source:q.source,mode:q.mode});
      pendingErrors={};pendingQuotes={};
      if(items.length&&window.__extUpdates)window.__extUpdates(items);
    },cfg&&cfg.optSlowDomUpdate?500:200);
  }
  function pushAllQuotes(){for(const q of Object.values(quoteStore))pendingQuotes[q.key]=q;scheduleFlush();}

  // ---- diagnostics (same aggregation/text as Mac) ----
  function diagnosticsText(){
    const now=Date.now(),pollStale=Math.max(45,cfg.refreshInterval*2+15)*1000;
    const fmt=d=>{if(!d)return L("never","아직 없음");
      const t=new Date(d),age=Math.max(0,Math.floor((now-d)/1000));
      const hh=String(t.getHours()).padStart(2,"0"),mm=String(t.getMinutes()).padStart(2,"0"),ss=String(t.getSeconds()).padStart(2,"0");
      const ageText=age>999?"999+":String(age).padStart(3," ");
      return `${hh}:${mm}:${ss} (${ageText}${L("s ago","초 전")})`;};
    const countText=n=>n>99?"99+":String(n).padStart(2," ");
    const modeText=m=>({live:L("live","실시간"),polling:L("polling","폴링"),
      mixed:L("live+polling","실시간+폴링"),stale:L("stale","오래됨"),
      error:L("failed/waiting","실패/대기")}[m]||L("waiting","대기"));
    const lines=[L("Last update overall: ","전체 마지막 갱신: ")+fmt(lastDataAt)];
    const preferred=["binance","bybit","okx","upbit","yahoo"],present=new Set();
    quoteJobs.forEach(j=>present.add(j.source));
    Object.keys(sourceDiag).forEach(s=>present.add(s));
    const ordered=preferred.filter(s=>present.has(s))
      .concat([...present].filter(s=>!preferred.includes(s)).sort());
    if(!ordered.length)lines.push(L("No source data yet.","아직 소스 데이터가 없어요."));
    for(const source of ordered){
      const diag=sourceDiag[source]||{};
      let live=0,poll=0,stale=0,errors=0;
      for(const job of quoteJobs){
        const quote=quoteStore[job.key];
        const ds=(quote&&quote.source)||(quoteKeyError[job.key]&&quoteKeyError[job.key].source)||job.source;
        if(ds!==source)continue;
        if(quote){
          const age=now-quote.at;
          if(quote.mode==="live"&&age<=30000)live++;
          else if(quote.mode==="polling"&&age<=pollStale)poll++;
          else stale++;
          if(quoteKeyError[job.key]&&quoteKeyError[job.key].at>quote.at)errors++;
        }else if(quoteKeyError[job.key])errors++;
      }
      let mode="waiting";
      if(live>0&&poll>0)mode="mixed";else if(live>0)mode="live";
      else if(poll>0)mode="polling";else if(diag.lastAt)mode="stale";
      else if(diag.lastErrorAt||errors>0)mode="error";
      // 소스마다 두 줄 고정 형식 (Mac과 동일)
      lines.push(`${source.toUpperCase()} · ${modeText(mode)} · ${L("last ","마지막 ")}${fmt(diag.lastAt)}`);
      let counts="  "+L(
        `live${countText(live)}/poll${countText(poll)}/stale${countText(stale)}/failed${countText(errors)}`,
        `실시간${countText(live)}/폴링${countText(poll)}/오래됨${countText(stale)}/실패${countText(errors)}`);
      if(diag.lastErrorAt&&(!diag.lastAt||diag.lastErrorAt>diag.lastAt))
        counts+=" · "+L("fail ","최근실패 ")+fmt(diag.lastErrorAt);
      lines.push(counts);
    }
    return lines.join("\n");
  }
  function publishDiagnostics(){
    try{localStorage.setItem("docktickertape.diagnostics",diagnosticsText());}catch(e){}
  }

  // ---- polling ----
  function num(v){if(v==null)return null;const n=Number(v);return Number.isFinite(n)?n:null;}
  async function refreshQuotes(includeStocks){
    if(refreshing&&Date.now()-refreshStartedAt<45000)return;
    refreshing=true;refreshStartedAt=Date.now();const myStart=refreshStartedAt;
    const generation=pollGeneration;
    const groups={};
    for(const job of quoteJobs){
      if(!job.ticker){storeQuoteError(job.key,job.source);continue;}
      if(!includeStocks&&job.source==="yahoo")continue;
      if(wsSubscribedKeys.has(job.key)){
        const q=quoteStore[job.key];
        if(q&&q.mode==="live"&&Date.now()-q.at<120000)continue;
        if(Date.now()-dataPageStartedAt<120000)continue;
      }
      (groups[job.source]=groups[job.source]||[]).push(job);
    }
    try{
      await Promise.all(Object.entries(groups).map(([src,jobs])=>runSourceWithFallback(src,jobs,generation)));
    }finally{if(refreshStartedAt===myStart)refreshing=false;}
  }
  async function runSourceWithFallback(source,jobs,generation){
    const doneKeys=await runSource(source,jobs,generation);
    if(generation!==pollGeneration)return;
    if(safeSource(cfg.dataSource)!=="auto")return;
    const fallbacks={binance:["bybit","okx"],bybit:["okx","binance"],
      okx:["bybit","binance"],upbit:[],yahoo:[]};
    let missing=jobs.filter(job=>{
      if(doneKeys.has(job.key))return false;
      const own=String(job.symbol.source||"").toLowerCase();
      return !own||own==="auto";
    });
    for(const alt of (fallbacks[source]||[])){
      if(!missing.length)break;
      const altJobs=missing.map(job=>{
        const ticker=sourceTicker(job.symbol,alt);
        return ticker?{symbol:job.symbol,key:job.key,source:alt,ticker:ticker,perp:job.perp}:null;
      }).filter(Boolean);
      if(!altJobs.length)continue;
      const altDone=await runSource(alt,altJobs,generation);
      missing=missing.filter(j=>!altDone.has(j.key));
    }
  }
  async function runSource(source,jobs,generation){
    const doneKeys=new Set();
    if(!jobs.length)return doneKeys;
    const diag=sourceDiag[source]||(sourceDiag[source]={});
    diag.lastAttemptAt=Date.now();
    const distinguishes=["binance","bybit","okx"].includes(source);
    const marketKey=(ticker,perp)=>ticker+"|"+(distinguishes&&perp?"P":"S");
    const byTicker={};
    for(const job of jobs)if(job.ticker)
      (byTicker[marketKey(job.ticker,job.perp)]=byTicker[marketKey(job.ticker,job.perp)]||[]).push(job);
    const put=(ticker,price,pct,perp)=>{
      if(generation!==pollGeneration)return;
      if(price==null||pct==null)return;
      for(const job of byTicker[marketKey(ticker,!!perp)]||[]){
        storeQuote(job.key,job.symbol.proName,price,pct,source,"polling");
        doneKeys.add(job.key);
      }
    };
    const finish=()=>{
      if(generation!==pollGeneration)return doneKeys;
      for(const job of jobs)if(!doneKeys.has(job.key))storeQuoteError(job.key,source);
      const d=sourceDiag[source]||(sourceDiag[source]={});
      if(doneKeys.size===0)d.lastErrorAt=Date.now();else d.lastSuccessAt=Date.now();
      return doneKeys;
    };
    const json=async url=>{
      const r=await httpText(url);
      if(!r.text)return null;
      try{return JSON.parse(r.text);}catch(e){return null;}
    };
    if(source==="binance"){
      // Mac과 동일: 현물은 symbols=로 필요한 종목만, 선물은 1종목이면
      // symbol=, 그 외 전 종목 받되 추출 단계에서 필요한 것만 고른다.
      // 필터 요청이 거부되면 전 종목으로 한 번만 폴백.
      const binanceURL=(perp,filtered)=>{
        const wanted=[...new Set(jobs.filter(j=>j.perp===perp)
          .map(j=>j.ticker).filter(Boolean))].sort();
        if(perp){
          if(filtered&&wanted.length===1)
            return "https://fapi.binance.com/fapi/v1/ticker/24hr?symbol="+wanted[0];
          return "https://fapi.binance.com/fapi/v1/ticker/24hr";
        }
        if(filtered&&wanted.length&&wanted.length<=100)
          return "https://data-api.binance.vision/api/v3/ticker/24hr?symbols="+
            encodeURIComponent(JSON.stringify(wanted));
        return "https://data-api.binance.vision/api/v3/ticker/24hr";
      };
      const fetchBinance=async(perp,filtered)=>{
        const wanted=new Set(jobs.filter(j=>j.perp===perp).map(j=>j.ticker));
        const root=await json(binanceURL(perp,filtered));
        if(filtered&&root==null&&generation===pollGeneration){
          await fetchBinance(perp,false);return;
        }
        const list=Array.isArray(root)?root:(root&&typeof root==="object"?[root]:[]);
        for(const item of list)
          if(item.symbol&&wanted.has(item.symbol))
            put(item.symbol,num(item.lastPrice),num(item.priceChangePercent),perp);
      };
      if(jobs.some(j=>j.perp))await fetchBinance(true,true);
      if(jobs.some(j=>!j.perp&&!doneKeys.has(j.key)))await fetchBinance(false,true);
    }else if(source==="bybit"){
      const fetchBybit=async(category,perp)=>{
        const root=await json("https://api.bybit.com/v5/market/tickers?category="+category);
        const list=(root&&root.result&&root.result.list)||[];
        const wanted=new Set(jobs.filter(j=>j.perp===perp).map(j=>j.ticker));
        for(const item of list){
          const pcnt=num(item.price24hPcnt);
          if(item.symbol&&wanted.has(item.symbol)&&pcnt!=null)
            put(item.symbol,num(item.lastPrice),pcnt*100,perp);
        }
      };
      if(jobs.some(j=>j.perp))await fetchBybit("linear",true);
      if(jobs.some(j=>!j.perp&&!doneKeys.has(j.key)))await fetchBybit("spot",false);
    }else if(source==="okx"){
      const fetchOKX=async(instType,perp)=>{
        const root=await json("https://www.okx.com/api/v5/market/tickers?instType="+instType);
        const list=(root&&root.data)||[];
        const wanted=new Set(jobs.filter(j=>j.perp===perp).map(j=>j.ticker));
        for(const item of list){
          const last=num(item.last),open=num(item.open24h);
          if(item.instId&&wanted.has(item.instId)&&last!=null&&open)
            put(item.instId,last,(last-open)/open*100,perp);
        }
      };
      if(jobs.some(j=>j.perp))await fetchOKX("SWAP",true);
      if(jobs.some(j=>!j.perp&&!doneKeys.has(j.key)))await fetchOKX("SPOT",false);
    }else if(source==="upbit"){
      const codes=[...new Set(jobs.map(j=>j.ticker).filter(Boolean))].sort().join(",");
      const list=await json("https://api.upbit.com/v1/ticker?markets="+codes);
      if(Array.isArray(list))for(const item of list){
        const rate=num(item.signed_change_rate);
        if(item.market&&rate!=null)put(item.market,num(item.trade_price),rate*100,false);
      }
    }else if(source==="yahoo"){
      // 종목별 요청 동시 4개 제한 + 백오프 재시도 (Mac과 동일)
      if(Object.keys(yahooNegativeCache).length>512)
        for(const k of Object.keys(yahooNegativeCache))
          if(Date.now()-yahooNegativeCache[k]>=900000)delete yahooNegativeCache[k];
      const tickers=[...new Set(jobs.map(j=>j.ticker).filter(Boolean))].sort()
        .filter(t=>!yahooNegativeCache[t]||
          Date.now()-yahooNegativeCache[t]>=900000);
      let pending=tickers.map(t=>({ticker:t,attempt:0})),inFlight=0;
      await new Promise(resolveAll=>{
        let remaining=tickers.length;
        if(!remaining){resolveAll();return;}
        const pump=()=>{
          while(inFlight<4&&pending.length){
            const item=pending.shift();inFlight++;
            const host=item.attempt===1?"query2":"query1";
            const url=`https://${host}.finance.yahoo.com/v8/finance/chart/`+
              encodeURIComponent(item.ticker)+"?range=1d&interval=1d";
            httpText(url).then(r=>{
              inFlight--;
              let price=null,prev=null;
              try{
                const root=r.text?JSON.parse(r.text):null;
                const meta=root&&root.chart&&root.chart.result&&root.chart.result[0]&&root.chart.result[0].meta;
                if(meta){price=num(meta.regularMarketPrice);
                  prev=num(meta.chartPreviousClose)!=null?num(meta.chartPreviousClose):num(meta.previousClose);}
              }catch(e){}
              if(price!=null&&prev){
                if(generation===pollGeneration)delete yahooNegativeCache[item.ticker];
                put(item.ticker,price,(price-prev)/prev*100,false);
                if(--remaining===0)resolveAll();
              }else{
                const transient=r.status===0||r.status===403||
                  r.status===429||r.status>=500;
                if(transient&&item.attempt<2){
                  const delay=item.attempt===0?500:1500;
                  setTimeout(()=>{pending.push({ticker:item.ticker,attempt:item.attempt+1});pump();},delay);
                }else{
                  if(!transient&&generation===pollGeneration)
                    yahooNegativeCache[item.ticker]=Date.now();
                  if(--remaining===0)resolveAll();
                }
              }
              pump();
            });
          }
        };
        pump();
      });
    }
    return finish();
  }

  // ---- WebSocket ----
  function wsJobs(c){
    const groups={};
    for(const job of quoteJobsFor(c)){
      if(!["binance","bybit","okx","upbit"].includes(job.source)||!job.ticker)continue;
      const groupKey=(job.source!=="upbit"&&!job.perp)?job.source+"-spot":job.source;
      (groups[groupKey]=groups[groupKey]||[]).push(
        {key:job.key,pro:job.symbol.proName,ticker:job.ticker,perp:job.perp});
    }
    return groups;
  }
  function wsBaseSource(groupKey){
    return groupKey.endsWith("-spot")
      ?{base:groupKey.slice(0,-5),spot:true}:{base:groupKey,spot:false};
  }
  function restartWebSockets(c){
    const groups=wsJobs(c);
    const sig=Object.keys(groups).sort().map(src=>
      src+":"+groups[src].map(j=>j.key+"="+j.ticker).sort().join(",")).join(";");
    if(sig===wsSignature&&Object.keys(wsTasks).length)return;
    wsSignature=sig;wsGeneration++;const gen=wsGeneration;
    for(const t of Object.values(wsTasks))try{t.close();}catch(e){}
    wsTasks={};
    for(const t of Object.values(wsPingTimers))clearInterval(t);wsPingTimers={};
    for(const t of Object.values(wsReconnectTimers))clearTimeout(t);wsReconnectTimers={};
    wsRetry={};bybitWSCache={};wsSubscribedKeys=new Set();
    for(const [src,jobs] of Object.entries(groups)){
      if(!jobs.length)continue;
      if(wsBaseSource(src).base==="binance"){
        validateBinance(jobs).then(valid=>{
          if(gen===wsGeneration&&valid.length)connectWS(src,valid,gen);
        });
      }else connectWS(src,jobs,gen);
    }
  }
  async function validateBinance(jobs){
    const perp=jobs.length?jobs[0].perp:true;
    const url=perp?"https://fapi.binance.com/fapi/v1/exchangeInfo"
                  :"https://data-api.binance.vision/api/v3/exchangeInfo";
    const r=await httpText(url,10000);
    try{
      const obj=r.text?JSON.parse(r.text):null;
      const list=obj&&obj.symbols;
      if(Array.isArray(list)){
        const trading=new Set(list.filter(s=>s.status==="TRADING").map(s=>s.symbol));
        if(trading.size)return jobs.filter(j=>trading.has(j.ticker));
      }
    }catch(e){}
    return jobs;
  }
  function connectWS(source,jobs,gen){
    const {base,spot}=wsBaseSource(source);
    const tickers=[...new Set(jobs.map(j=>j.ticker))].sort();
    let urlStr;
    if(base==="binance"){
      const host=spot?"wss://stream.binance.com:9443":"wss://fstream.binance.com";
      urlStr=host+"/stream?streams="+tickers.map(t=>t.toLowerCase()+"@miniTicker").join("/");
    }else if(base==="bybit")urlStr=spot?"wss://stream.bybit.com/v5/public/spot":"wss://stream.bybit.com/v5/public/linear";
    else if(base==="okx")urlStr="wss://ws.okx.com:8443/ws/v5/public";
    else urlStr="wss://api.upbit.com/websocket/v1";
    jobs.forEach(j=>wsSubscribedKeys.add(j.key));
    let task;
    try{task=new WebSocket(urlStr);}catch(e){scheduleWSReconnect(source,jobs,gen);return;}
    task.binaryType="arraybuffer";
    wsTasks[source]=task;
    task.onopen=()=>{
      if(gen!==wsGeneration||wsTasks[source]!==task)return;
      let sub=null;
      if(base==="bybit")sub=JSON.stringify({op:"subscribe",args:tickers.map(t=>"tickers."+t)});
      else if(base==="okx")sub=JSON.stringify({op:"subscribe",args:tickers.map(t=>({channel:"tickers",instId:t}))});
      else if(base==="upbit")sub=JSON.stringify([{ticket:"docktickertape"},{type:"ticker",codes:tickers}]);
      if(sub)try{task.send(sub);}catch(e){}
      if(base==="bybit"||base==="okx"){
        clearInterval(wsPingTimers[source]);
        wsPingTimers[source]=setInterval(()=>{
          if(gen!==wsGeneration)return;
          try{task.send(base==="bybit"?'{"op":"ping"}':"ping");}catch(e){}
        },20000);
      }
    };
    task.onmessage=ev=>{
      if(gen!==wsGeneration||wsTasks[source]!==task)return;
      wsRetry[source]=0;
      let text=null;
      if(typeof ev.data==="string")text=ev.data;
      else if(ev.data instanceof ArrayBuffer)text=new TextDecoder().decode(ev.data);
      if(text&&text!=="pong")handleWSMessage(source,jobs,text);
    };
    const onFail=()=>{
      if(gen!==wsGeneration||wsTasks[source]!==task)return;
      jobs.forEach(j=>wsSubscribedKeys.delete(j.key));
      delete wsTasks[source];
      clearInterval(wsPingTimers[source]);delete wsPingTimers[source];
      scheduleWSReconnect(source,jobs,gen);
    };
    task.onerror=onFail;task.onclose=onFail;
  }
  function scheduleWSReconnect(source,jobs,gen){
    if(wsReconnectTimers[source])return;
    const retry=wsRetry[source]||0;wsRetry[source]=retry+1;
    const delay=Math.min(30,Math.pow(2,retry))*1000+Math.random()*500;
    wsReconnectTimers[source]=setTimeout(()=>{
      delete wsReconnectTimers[source];
      if(gen!==wsGeneration)return;
      if(wsBaseSource(source).base==="binance"){
        validateBinance(jobs).then(valid=>{
          if(gen===wsGeneration&&valid.length)connectWS(source,valid,gen);
        });
      }else connectWS(source,jobs,gen);
    },delay);
  }
  function handleWSMessage(source,jobs,text){
    const base=wsBaseSource(source).base;
    let obj;try{obj=JSON.parse(text);}catch(e){return;}
    const put=(ticker,price,pct)=>{
      for(const j of jobs)if(j.ticker===ticker)
        storeQuote(j.key,j.pro,price,pct,base,"live");
    };
    if(base==="binance"&&obj&&typeof obj==="object"){
      const d=obj.data||obj,c=num(d.c),o=num(d.o);
      if(d.s&&c!=null&&o)put(d.s,c,(c-o)/o*100);
    }else if(base==="bybit"&&obj&&obj.data&&obj.data.symbol){
      const cacheKey=source+":"+obj.data.symbol;
      if(Object.keys(bybitWSCache).length>8192)bybitWSCache={};
      const cur=Object.assign(bybitWSCache[cacheKey]||{},obj.data);
      bybitWSCache[cacheKey]=cur;
      const last=num(cur.lastPrice),pcnt=num(cur.price24hPcnt);
      if(last!=null&&pcnt!=null)put(obj.data.symbol,last,pcnt*100);
    }else if(base==="okx"&&obj&&Array.isArray(obj.data)){
      for(const d of obj.data){
        const last=num(d.last),open=num(d.open24h);
        if(d.instId&&last!=null&&open)put(d.instId,last,(last-open)/open*100);
      }
    }else if(base==="upbit"&&obj&&obj.code){
      const price=num(obj.trade_price),rate=num(obj.signed_change_rate);
      if(price!=null&&rate!=null)put(obj.code,price,rate*100);
    }
  }

  function restartDataEngine(c){
    cfg=c;
    const jobs=quoteJobsFor(c);
    const sig=jobs.map(j=>j.key+"="+(j.ticker||"-")).sort().join(",")+
      "|refresh="+c.refreshInterval+"|global="+safeSource(c.dataSource);
    if(sig===dataSignature&&pollTimer){
      quoteJobs=jobs;restartWebSockets(c);
      setTimeout(pushAllQuotes,600);setTimeout(pushAllQuotes,1800);
      return;
    }
    dataSignature=sig;pollGeneration++;refreshing=false;quoteJobs=jobs;
    const keys=new Set(jobs.map(j=>j.key));
    for(const k of Object.keys(pendingQuotes))if(!keys.has(k))delete pendingQuotes[k];
    for(const k of Object.keys(pendingErrors))if(!keys.has(k))delete pendingErrors[k];
    for(const k of Object.keys(quoteStore))if(!keys.has(k))delete quoteStore[k];
    for(const k of Object.keys(quoteKeyError))if(!keys.has(k))delete quoteKeyError[k];
    for(const job of jobs)if(!sourceDiag[job.source])sourceDiag[job.source]={};
    dataPageStartedAt=Date.now();
    clearInterval(pollTimer);clearInterval(watchdogTimer);
    pollTimer=setInterval(()=>refreshQuotes(true),Math.max(5,c.refreshInterval)*1000);
    watchdogTimer=setInterval(()=>{
      if(Date.now()-lastCoinFallbackAt<60000)return;
      const wsSources=new Set(["binance","bybit","okx","upbit"]);
      const stale=quoteJobs.some(job=>{
        if(!wsSources.has(job.source)||!job.ticker)return false;
        if(!wsSubscribedKeys.has(job.key))return false;
        const q=quoteStore[job.key];
        if(q&&q.mode==="live")return Date.now()-q.at>120000;
        return Date.now()-dataPageStartedAt>120000;
      });
      if(stale){lastCoinFallbackAt=Date.now();refreshQuotes(false);}
    },10000);
    restartWebSockets(c);
    refreshQuotes(true);
    setTimeout(pushAllQuotes,600);
    clearInterval(diagTimer);
    diagTimer=setInterval(publishDiagnostics,1000);publishDiagnostics();
  }
  function applyResourceOptions(o){
    if(cfg&&o)cfg.optSlowDomUpdate=o.domFlushMs>=500;
  }
  return{restartDataEngine:restartDataEngine,refreshQuotes:refreshQuotes,
         applyResourceOptions:applyResourceOptions,
         diagnosticsText:diagnosticsText,pushAllQuotes:pushAllQuotes};
})();

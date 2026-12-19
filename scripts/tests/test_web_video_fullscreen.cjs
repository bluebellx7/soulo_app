const fs=require('fs'),path=require('path'),assert=require('node:assert/strict');
const {chromium}=require(process.env.SOULO_PLAYWRIGHT_MODULE||'playwright');
const root=path.resolve(__dirname,'../..');
const swift=fs.readFileSync(path.join(root,'Soulo/Source/Services/ReadingTools/WebMediaPlaybackBridge.swift'),'utf8');
const source=swift.match(/static let source = #"""\n([\s\S]*?)\n\s*"""#/)[1];
const overlay=fs.readFileSync(path.join(root,'Soulo/Resources/UserScripts/overlay-controls.js'),'utf8');
(async()=>{const browser=await chromium.launch({headless:true});try{
 const page=await browser.newPage({hasTouch:true,viewport:{width:390,height:844}});
 await page.setContent('<meta name="viewport" content="width=device-width,initial-scale=1"><video id="v" playsinline style="width:340px;height:200px"></video>');
 await page.evaluate(()=>{
  window.messages=[];window.nativeCalls=0;window.documentCalls=0;
  window.mediaReady=4;
  window.webkit={messageHandlers:{souloVideoOrientation:{postMessage(body){messages.push(body)}}}};
  const v=document.getElementById('v');
  Object.defineProperties(v,{readyState:{get:()=>mediaReady},videoWidth:{get:()=>640},videoHeight:{get:()=>360},paused:{get:()=>false,configurable:true}});
  v.webkitEnterFullscreen=()=>{nativeCalls++;v.dispatchEvent(new Event('webkitbeginfullscreen'))};
  v.requestFullscreen=()=>{documentCalls++;return Promise.resolve()};
 });
 await page.evaluate(overlay+'\n'+source);await page.waitForSelector('[data-video-toggle]',{state:'visible'});
 await page.evaluate(()=>document.querySelector('[data-video-toggle]').click());
 assert.equal(await page.evaluate(()=>messages.some(m=>m.action==='fullscreenPlayer')),false);
 await page.locator('[data-video-toggle]').click();
 const mini=page.locator('[data-video-mini]');
 assert.ok(await mini.isVisible());
 // Read both boxes in one layout pass: expansion repositions the entire row.
 assert.ok(await mini.evaluate(button=>button.getBoundingClientRect().x <
   button.parentElement.querySelector('[data-video-download]').getBoundingClientRect().x));
 await mini.evaluate(node=>node.click());
 assert.equal(await page.evaluate(()=>messages.some(m=>m.action==='miniPlayer')),false);
 await mini.click();
 const miniRequest=await page.evaluate(()=>messages.find(m=>m.action==='miniPlayer'));
 assert.equal(miniRequest.token,await page.locator('#v').getAttribute('data-soulo-media-id'));
 assert.equal(await page.evaluate(()=>messages.some(m=>m.action==='fullscreenPlayer')),false);
 await page.locator('[data-video-toggle]').click();
 // A page can suppress WebKit's compatibility click. A trusted tap must still
 // hand off once, while a drag or a cancelled contact must leave the menu open.
 const requests=()=>page.evaluate(()=>messages.filter(m=>m.action==='miniPlayer').length);
 const touch=await page.context().newCDPSession(page);
 // The toolbar animates in. Compute touch coordinates only after the buttons settle.
 await mini.tap({trial:true});
 const bounds=await mini.boundingBox();
 const point={x:bounds.x+bounds.width/2,y:bounds.y+bounds.height/2};
 const contact=(type,...touchPoints)=>touch.send('Input.dispatchTouchEvent',{type,touchPoints});
 await contact('touchStart',point);
 await contact('touchMove',{...point,x:point.x+16});
 await contact('touchEnd');
 await contact('touchStart',point);
 await contact('touchCancel');
 await contact('touchStart',point);
 await page.waitForTimeout(550);
 await contact('touchEnd');
 assert.equal(await requests(),1);
 await mini.evaluate(button=>button.addEventListener('touchstart',e=>e.preventDefault(),{once:true,passive:false}));
 await mini.tap();
 assert.equal(await requests(),2,'A suppressed compatibility click must not swallow the tap');
 await page.locator('[data-video-toggle]').click();
 await mini.tap();
 await page.waitForTimeout(350);
 assert.equal(await requests(),3,'A touch and its compatibility click are a single command');
 await page.locator('[data-video-toggle]').click();
 await page.getByRole('button',{name:'Fullscreen',exact:true}).click();
 assert.equal(await page.evaluate(()=>nativeCalls),0,'The toolbar must hand off to the shared player');
 const token=await page.locator('#v').getAttribute('data-soulo-media-id');
 const handoff=await page.evaluate(()=>messages.find(m=>m.action==='fullscreenPlayer'));
 assert.equal(handoff.token,token);assert.equal(handoff.landscape,true);assert.equal(handoff.play,true);
 // The coordinator's native orientation API retains the legacy AVKit fallback.
 await page.evaluate(token=>window.__souloVideoOrientation.landscape(token),token);
 assert.equal(await page.evaluate(()=>nativeCalls),1);
 assert.equal(await page.locator('#v').evaluate(v=>v.style.cssText),'width: 340px; height: 200px;','Native fullscreen must not resize the site video or trigger its player rebuild');
 assert.equal(await page.evaluate(()=>documentCalls),0,'Prefer native AVKit over the page fullscreen API on iOS');
 assert.deepEqual(await page.evaluate(()=>messages.filter(m=>['prepare','begin','end','failed'].includes(m.action)).map(m=>m.action)),['prepare'],'Synthetic WebKit events must not impersonate a native transition');
 await page.evaluate(()=>{document.dispatchEvent(new Event('fullscreenchange'));document.getElementById('v').dispatchEvent(new Event('webkitpresentationmodechanged'))});
 await page.waitForTimeout(200);
 assert.equal(await page.evaluate(()=>messages.filter(m=>m.action==='end').length),0,'Page fullscreen changes must not restore portrait during a native video transition');
 await page.evaluate(()=>document.getElementById('v').dispatchEvent(new Event('webkitendfullscreen')));
 assert.equal(await page.evaluate(()=>messages.filter(m=>m.action==='end').length),0,'A synthetic native exit must be ignored');
 await page.evaluate(()=>dispatchEvent(new Event('pagehide')));
 assert.equal(await page.evaluate(()=>messages.filter(m=>m.action==='end').length),1);
 assert.equal(await page.locator('#v').evaluate(v=>v.style.width),'340px');
 // Later playlist/feed entries may still be loading when the user taps.
 await page.evaluate(()=>{
  mediaReady=0;window.playCalls=0;window.entryAttempts=0;
  const v=document.getElementById('v');
  Object.defineProperty(v,'paused',{get:()=>true,configurable:true});
  v.play=()=>{playCalls++;return new Promise(resolve=>window.finishPlay=resolve)};
  v.webkitEnterFullscreen=()=>{entryAttempts++;if(mediaReady<2)throw new Error('Video is not ready');nativeCalls++;v.dispatchEvent(new Event('webkitbeginfullscreen'))};
 });
 await page.evaluate(token=>window.__souloVideoOrientation.landscape(token),token);
 assert.equal(await page.evaluate(()=>playCalls),1);
 assert.equal(await page.evaluate(()=>entryAttempts),0,'Never transfer an unloaded later video to AVKit');
 await page.evaluate(()=>{mediaReady=4;document.getElementById('v').dispatchEvent(new Event('loadeddata'));finishPlay()});
 await page.waitForFunction(()=>nativeCalls===2);
 assert.equal(await page.evaluate(()=>entryAttempts),1);
 await page.evaluate(()=>dispatchEvent(new Event('pagehide')));
 assert.equal(await page.evaluate(()=>messages.filter(m=>m.action==='failed').length),0);
 // When AVKit rejects entry, try the supported document API in the same action.
 await page.evaluate(()=>{
  const v=document.getElementById('v');Object.defineProperty(v,'paused',{get:()=>false,configurable:true});
  v.webkitEnterFullscreen=()=>{throw new Error('Native entry unavailable')};
  Object.defineProperty(document,'fullscreenEnabled',{value:true,configurable:true});
  v.requestFullscreen=()=>{documentCalls++;Object.defineProperty(document,'fullscreenElement',{value:v,configurable:true});document.dispatchEvent(new Event('fullscreenchange'));return Promise.resolve()};
 });
 await page.evaluate(token=>window.__souloVideoOrientation.landscape(token),token);
 assert.equal(await page.evaluate(()=>documentCalls),1,'Native rejection must not prevent a supported fullscreen fallback');
 await page.evaluate(()=>{Object.defineProperty(document,'fullscreenElement',{value:null,configurable:true});document.dispatchEvent(new Event('fullscreenchange'))});
 // Leaving while a late video loads must cancel its deferred fullscreen entry.
 await page.evaluate(()=>{
  mediaReady=0;const v=document.getElementById('v');Object.defineProperty(v,'paused',{get:()=>true,configurable:true});
  v.play=()=>new Promise(resolve=>window.finishPlay=resolve);
 });
 await page.evaluate(token=>window.__souloVideoOrientation.landscape(token),token);
 const before=await page.evaluate(()=>messages.filter(m=>m.action==='prepare').length);
 await page.evaluate(()=>{dispatchEvent(new Event('pagehide'));mediaReady=4;document.getElementById('v').dispatchEvent(new Event('loadeddata'));finishPlay()});
 await page.waitForTimeout(50);
 assert.equal(await page.evaluate(()=>messages.filter(m=>m.action==='prepare').length),before,'A completed old load must not reopen fullscreen after navigation');
 assert.equal(await page.evaluate(()=>messages.filter(m=>m.action==='failed').length),0);
 // Use an intercepted page, so no test depends on a live account or a CDN URL.
 await page.route('https://m.youtube.com/**',route=>route.fulfill({contentType:'text/html',
   body:'<meta name="viewport" content="width=device-width,initial-scale=1"><div style="transform:translateY(100px);overflow:hidden;height:200px"><video id="v" style="width:340px;height:200px"></video></div>'}));
 await page.goto('https://m.youtube.com/watch?v=testvideo01');
 await page.evaluate(()=>{
  window.messages=[];window.nativeCalls=0;
  window.webkit={messageHandlers:{souloVideoOrientation:{postMessage(body){messages.push(body)}}}};
  const v=window.original=document.querySelector('video');
  Object.defineProperties(v,{currentSrc:{value:'blob:https://m.youtube.com/fixture'},readyState:{get:()=>4},
   videoWidth:{get:()=>640},videoHeight:{get:()=>360},paused:{get:()=>false}});
  v.webkitEnterFullscreen=()=>nativeCalls++;
 });
 await page.evaluate(overlay+'\n'+source);
 await page.locator('[data-video-toggle]').click();
 await mini.tap();
 const yt=page.locator('#v');
 const ytToken=await yt.getAttribute('data-soulo-media-id');
 assert.ok(await yt.evaluate(v=>v===original&&!v.controls&&!v.hasAttribute('popover')));
 assert.equal(await page.evaluate(token=>window.__souloVideoOrientation.playInPage(token,true,false),ytToken),false);
 await page.locator('[data-video-toggle]').click();
 await page.getByRole('button',{name:'Fullscreen',exact:true}).click();
 assert.equal(await page.evaluate(()=>nativeCalls),0);
 assert.deepEqual(await page.evaluate(()=>messages.filter(m=>['miniPlayer','fullscreenPlayer','miniFailed'].includes(m.action))
    .map(m=>[m.action,m.token])),[['miniPlayer',ytToken],['fullscreenPlayer',ytToken]]);
 // Unrelated page-only embedded videos retain the WebKit fallback.
 await page.route('https://www.fixture.test/**',route=>route.fulfill({contentType:'text/html',
   body:'<video id="embed" style="width:320px;height:190px"></video>'}));
 await page.evaluate(()=>{const f=document.createElement('iframe');f.src='https://www.fixture.test/embed/testvideo01';document.body.append(f)});
 const frame=page.frameLocator('iframe');
 await frame.locator('#embed').waitFor();
 const embedded=page.frames().find(f=>f.url().includes('fixture.test'));
 await embedded.evaluate(()=>{
  window.messages=[];window.pipRequests=0;
  window.webkit={messageHandlers:{souloVideoOrientation:{postMessage(body){messages.push(body)}}}};
  Object.defineProperties(document.getElementById('embed'),{paused:{get:()=>false},
    webkitSupportsPresentationMode:{value:mode=>mode==='picture-in-picture'},
    webkitSetPresentationMode:{value:()=>pipRequests++}});
  Object.defineProperty(document,'pictureInPictureEnabled',{value:false});
 });
 await embedded.evaluate(overlay+'\n'+source);
 const requestPiP=()=>embedded.evaluate(()=>{
  const v=document.getElementById('embed');
  return window.__souloVideoOrientation.playInPage(v.getAttribute('data-soulo-media-id'),true,true);
 });
 assert.ok(await requestPiP());
 assert.equal(await embedded.evaluate(()=>pipRequests),1);
 await embedded.evaluate(()=>document.getElementById('embed').disablePictureInPicture=true);
 assert.ok(await requestPiP());
 assert.equal(await embedded.evaluate(()=>pipRequests),1);
 assert.equal(await embedded.evaluate(()=>messages.filter(m=>m.action==='miniFailed').length),1);
 // A presentation-mode exit can arrive before (or without) webkitendfullscreen.
 // Deliver WebKit callbacks directly because Chromium has no native AVKit events.
 const replay=await browser.newPage({viewport:{width:390,height:844}});
 await replay.setContent('<video playsinline style="width:340px;height:200px"></video>');
 await replay.evaluate(()=>{
  const v=document.querySelector('video'), callbacks=new Map(), install=v.addEventListener.bind(v);
  window.messages=[];window.opens=0;
  window.webkit={messageHandlers:{souloVideoOrientation:{postMessage(m){messages.push(m)}}}};
  v.addEventListener=(type,listener,...rest)=>{
   if(type.startsWith('webkit'))callbacks.set(type,listener);
   install(type,listener,...rest);
  };
  Object.defineProperties(v,{readyState:{value:4},videoWidth:{value:640},videoHeight:{value:360},
    paused:{value:false},webkitPresentationMode:{value:'inline',writable:true}});
  window.notifyMode=type=>callbacks.get(type)({target:v,type,isTrusted:true});
  v.webkitEnterFullscreen=()=>{opens++;v.webkitPresentationMode='fullscreen';notifyMode('webkitbeginfullscreen')};
 });
 await replay.evaluate(overlay+'\n'+source);
 await replay.waitForSelector('video[data-soulo-media-id]',{state:'attached'});
 const replayState=await replay.evaluate(()=>{
  const v=document.querySelector('video'), token=v.getAttribute('data-soulo-media-id');
  const enter=()=>window.__souloVideoOrientation.landscape(token);
  enter();
  v.currentTime=23;
  v.dispatchEvent(new Event('seeked'));
  v.webkitPresentationMode='inline';
  notifyMode('webkitpresentationmodechanged');
  const reopened=enter();
  notifyMode('webkitendfullscreen');
  return {opens,reopened,ends:messages.filter(m=>m.action==='end').length};
 });
 assert.deepEqual(replayState,{opens:2,reopened:true,ends:2},'Returning inline must release the previous fullscreen session');
 await replay.close();
 console.log('Web video fullscreen: shared player, page-owned video, embedded PiP, exit and navigation passed');
}finally{await browser.close()}})().catch(e=>{console.error(e);process.exitCode=1});

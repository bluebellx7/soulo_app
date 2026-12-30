(() => {
'use strict';
const $=id=>document.getElementById(id), api=window.Soulo, key='soulo.orbit.v1';
const paths={
 pen:'M4 16 16 4q2-2 4 0t0 4L8 20l-5 1zM14 6l4 4',
 hide:'M3 3l18 18M9 5q8-2 13 7l-3 4M5 7l-3 5q5 9 14 6M9 9a4 4 0 0 0 6 6',
 sort:'M7 3v18m-4-14 4-4 4 4m6-4v18m-4-4 4 4 4-4',
 convert:'M7 4h9a5 5 0 0 1 5 5v4M18 10l3 3 2-3M17 20H8a5 5 0 0 1-5-5v-4M1 14l2-3 3 3M10 8l6 4-6 4z',
 wave:'M2 11v2m4-6v10m4-14v18m4-14v10m4-8v6m4-4v2',
 trim:'M3 5v14m18-14v14M7 10v4m3-7v10m4-9v8m3-6v4',
 tabs:'M10 8h8q3 0 3 3v7q0 3-3 3h-8q-3 0-3-3v-7q0-3 3-3ZM4 16q-2 0-2-3V6q0-3 3-3h8q3 0 3 2',
 home:'M3 10l9-7 9 7v9q0 2-2 2H5q-2 0-2-2Z M8 15q4 3 8 0',code:'M7 6l-5 6 5 6m10-12 5 6-5 6M14 4l-4 16',
 art:'M20 14q-3 2-6 0t-2 4q2 5-4 2A9 9 0 1 1 20 14M7 11h.5M10 7h.5M15 7h.5M18 10h.5',
 product:'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M10 17V7h3a3 3 0 1 1 0 6h-3',
 ai:'M11 3q1 8 9 9-8 1-9 9-1-8-9-9 8-1 9-9ZM19 3v4m-2-2h4',play:'M8 7h8q4 0 5 6l1 5q0 4-4 1l-3-3H9l-3 3q-4 3-4-1l1-5q1-6 5-6ZM6 12h4m-2-2v4m7-2h.2M18 10h.2',
 plus:'M5 12h14M12 5v14',close:'M6 6l12 12M6 18 18 6',menu:'M4 6h16M4 12h16M4 18h16',
 leaf:'M3 20q3-7 11-9M6 15Q3 7 14 6q6-1 7-3 0 17-13 14',gear:'M12 2l9 5v10l-9 5-9-5V7ZM16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0',
 search:'M17 10a7 7 0 1 1-14 0 7 7 0 0 1 14 0Zm-2 5 6 6',mic:'M9 6a3 3 0 0 1 6 0v6a3 3 0 0 1-6 0ZM5 11a7 7 0 1 0 14 0m-7 7v4',
 next:'M3 12h17m-7-7 7 7-7 7',back:'M21 12H4m7-7-7 7 7 7',link:'M9 15l6-6m-4-2 2-2a4 4 0 1 1 6 6l-2 2m-4 4-2 2a4 4 0 1 1-6-6l2-2',
 cloud:'M5 19a4 4 0 0 1 0-8 7 7 0 0 1 14 1 3.5 3.5 0 0 1 0 7Z',film:'M3 5h18v14H3ZM9 5v14M15 5v14M3 9h6m-6 6h6m6-6h6m-6 6h6',
 cut:'M8 6a3 3 0 1 1-6 0 3 3 0 1 1 6 0ZM8 18a3 3 0 1 1-6 0 3 3 0 1 1 6 0ZM7 8l13 12M7 16 20 4',
 audio:'M9 17V6l11-2v11M9 17a3 2.5 0 1 1-6 0 3 2.5 0 1 1 6 0Zm11-2a3 2.5 0 1 1-6 0 3 2.5 0 1 1 6 0Z',
 pdf:'M5 2h9l5 5v15H5ZM14 2v6h5M8 13h8m-8 4h6',cup:'M3 9h14v5q0 5-5 5H8q-5 0-5-5ZM17 10h2a3 3 0 0 1 0 6h-2M7 3l1 3m4-3 1 3M3 22h16',
 bookmark:'M5 3h14v18l-7-5-7 5Z',history:'M3 10a9 9 0 1 1 .3 6M2 5v6h5m5-4v6l4 2',guide:'M3 5q4-2 9 0 5-2 9 0v15q-4-2-9 0-5-2-9 0zM12 5v15',wall:'M3 4h18v16H3ZM3 17l6-7 5 6 3-3 4 4M15 8h.1',box:'M4 4h6v6H4zm10 0h6v6h-6zM4 14h6v6H4zm10 0h6v6h-6z'
};
function icon(name){return '<svg aria-hidden="true" viewBox="0 0 24 24"><path d="'+(paths[name]||paths.box)+'"/></svg>'}
function el(tag,cls='',text){const n=document.createElement(tag);n.className=cls;if(text!=null)n.textContent=text;return n}
function btn(text,fn,cls=''){const b=el('button',cls,text);b.type='button';b.onclick=fn;return b}
function link(name,url){const a=el('a','',name);a.href=url;return a}
function safe(raw){try{let url=new URL(raw);if(/^https?:$/.test(url.protocol)&&!url.username&&!url.password)return url.href}catch{}return ''}
const groups=[
 ['主页','home'],['编程','code'],['设计','art'],['产品','product'],['AI','ai'],['摸鱼','play']
];
const shelves=[
 '淘宝 淘 ff6100 www.taobao.com|京东 JD e9253b www.jd.com|百度 度 265fff www.baidu.com|天猫 猫 d80626 www.tmall.com|小红书 小红书 f82a4c www.xiaohongshu.com|抖音 ♪ 08090c www.douyin.com|metaso M 244dda metaso.cn|豆包 豆 1b9fc8 www.doubao.com|稿定设计 稿 2961f5 www.gaoding.com|WorkBuddy W 079880 www.workbuddy.cn|通义千问 千 4753e1 www.qianwen.com|携程网 旅 1388fe www.ctrip.com|即梦AI 梦 09202d jimeng.jianying.com',
 'GitHub GH 161b22 github.com|V2EX V2 344862 www.v2ex.com|掘金 掘 176eff juejin.cn|MDN M 252629 developer.mozilla.org|开源中国 开 229366 www.oschina.net|CodePen ◇ 181b22 codepen.io|StackOverflow S f18a27 stackoverflow.com',
 'Figma F 423766 www.figma.com|Dribbble D e65591 dribbble.com|花瓣 花 e43e58 huaban.com|站酷 Z f5a110 www.zcool.com.cn|Behance B 296cff www.behance.net|Unsplash U 131617 unsplash.com|TinyPNG 压 4c9f74 tinypng.com',
 '少数派 π e55c45 sspai.com|36氪 36 2376dc 36kr.com|虎嗅 虎 343641 www.huxiu.com|产品猎人 P ed683f www.producthunt.com|腾讯文档 文 217ce8 docs.qq.com|飞书 飞 1979c5 www.feishu.cn|知乎 知 177dec www.zhihu.com',
 'DeepSeek D 4c79ea chat.deepseek.com|千问 千 6854d6 www.qianwen.com|豆包 豆 1b9fc8 www.doubao.com|Kimi K 191919 www.kimi.com|metaso M 244dda metaso.cn|ChatGPT ◎ 12987e chatgpt.com|文心 文 3566de chat.baidu.com',
 '哔哩哔哩 B fd87b1 www.bilibili.com|爱奇艺 奇 20bc51 www.iqiyi.com|微信读书 读 377fe4 weread.qq.com|全历史 史 825f44 www.allhistory.com|豆瓣 豆 28a153 www.douban.com|网易云音乐 ♪ e54343 music.163.com|下厨房 厨 e77b25 www.xiachufang.com'
];
const today=()=>new Date(), pad=n=>String(n).padStart(2,'0');
function iso(d){return [d.getFullYear(),pad(d.getMonth()+1),pad(d.getDate())].join('-')}
function nextYear(){return (today().getFullYear()+1)+'-01-01'}
const defaults={active:0,theme:'sun',note:'',simple:false,seconds:false,off:'18:00',groups,links:{},hide:{},order:{},events:[['新年',nextYear()]],quotes:0};
let state=JSON.parse(JSON.stringify(defaults));
const scoped=typeof api?.getTemplateState==='function'&&typeof api?.setTemplateState==='function';
try{
 const saved=scoped?api.getTemplateState():JSON.parse(localStorage.getItem(key)||'null');
 if(saved?.groups?.length&&saved.groups.every(g=>Array.isArray(g)&&g.length===2)
    &&Array.isArray(saved.events)&&saved.links&&saved.order&&saved.hide)Object.assign(state,saved);
 if(!Number.isInteger(state.active)||!state.groups[state.active])state.active=0
}catch{}
let editing=false,timer,notice,drag=null,hotType=Number.isInteger(state.board)&&state.board>=0&&state.board<3?state.board:0;
function toast(t){$('toast').textContent=t;$('toast').hidden=false;clearTimeout(notice);notice=setTimeout(()=>$('toast').hidden=true,2400)}
function save(){
 try{
  if(scoped){if(!api.setTemplateState(state))throw Error()}
  else localStorage.setItem(key,JSON.stringify(state));
  return true
 }catch{toast('未能保存到本机，请精简内容后重试');return false}
}
function modal(title,...nodes){$('title').textContent=title;$('panel').replaceChildren(...nodes);if(!$('sheet').open){$('sheet').showModal();enter($('sheet'),0,10);api?.setChrome?.({modalOpen:true})}}
function closeSheet(){$('sheet').close()}
$('close').onclick=closeSheet;
$('sheet').onclose=()=>{
 if($('sheet').open)return;
 $('panel').replaceChildren();
 api?.setChrome?.({modalOpen:false})
};
$('sheet').onclick=e=>{if(e.target===$('sheet')){let r=e.target.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)closeSheet()}};
function field(type,label,value,max=68){
 const n=el('input');n.type=type;n.value=value;n.maxLength=max;n.placeholder=label;n.setAttribute('aria-label',label);return n
}
function available(id){
 const actions=api?.getContext?.()?.actions;
 return typeof api?.perform==='function'&&(!actions||actions.includes(id))
}
// Keep every native action visible to the market's permission scanner.
const nativeActions=new Map([
 ['tabs',()=>window.Soulo.perform('tabs')],
 ['platforms',()=>window.Soulo.perform('platforms')],
 ['wallpaper',()=>window.Soulo.perform('wallpaper')],
 ['bookmarks',()=>window.Soulo.perform('bookmarks')],
 ['history',()=>window.Soulo.perform('history')],
 ['quickLinks',()=>window.Soulo.perform('quickLinks')],
 ['extensions',()=>window.Soulo.perform('extensions')],
 ['settings',()=>window.Soulo.perform('settings')]
]);
function act(id){
 if(!nativeActions.has(id)||!available(id)){toast('请在 Soulo 中打开此功能');return}
 if($('sheet').open)closeSheet();
 nativeActions.get(id)()
}
function shortcut(id,title){
 const b=btn(title,()=>act(id));b.dataset.souloAction=id;return b
}
document.querySelectorAll('[data-icon]').forEach(n=>n.innerHTML=icon(n.dataset.icon));
const page=document.querySelector('main'),motion=matchMedia('(prefers-reduced-motion: reduce)');
function enter(node,x=0,y=0){
 if(!motion.matches)node.animate([{opacity:.82,transform:'translate('+x+'px,'+y+'px)'},{opacity:1,transform:'none'}],{duration:215,easing:'cubic-bezier(.2,.8,.2,1)'})
}
function showRail(){
 const open=!!state.rail&&!state.simple,rail=$('rail');
 rail.inert=rail.hidden=!open;$('toggle').hidden=open;
 document.body.classList.toggle('grouped',open);
 $('toggle').setAttribute('aria-expanded',String(open));
 const leaf=$('simple'),prefs=$('prefs'),holder=state.simple?page:rail;
 if(leaf.parentNode!==holder)holder.append(leaf);
 leaf.setAttribute('aria-label',state.simple?'退出极简模式':'极简模式');
 const gear=open?rail:page;
 if(prefs.parentNode!==gear||open&&prefs!==rail.lastElementChild)gear.append(prefs)
}
// Capture visible geometry once. Only transforms change between the two layouts.
function sidebar(open){
 if(open===!!state.rail)return;
 const targets=motion.matches?[]:[document.querySelector('header'),$('query').form,grid];
 const frames=targets.map(n=>n.getBoundingClientRect());
 state.rail=open;
 targets.forEach(n=>n.getAnimations().forEach(a=>a.cancel()));
 showRail();arrange();
 const end=targets.map(n=>n.getBoundingClientRect());
 targets.forEach((n,i)=>{
  const a=frames[i],b=end[i];
  if(!a.width||!b.width||b.bottom<0||b.top>innerHeight)return;
  const start='translate('+(a.x-b.x)+'px,'+(a.y-b.y)+'px) scale('+a.width/b.width+','+(n===grid?a.height/b.height:1)+')';
  n.animate([{transform:start},{transform:'none'}],{duration:260,easing:'cubic-bezier(.22,.74,.24,1)'})
 });
 save()
}
$('toggle').onclick=()=>sidebar(true);
$('fold').onclick=()=>sidebar(false);
document.addEventListener('keydown',e=>{
 if(e.key==='Escape'&&!$('sheet').open&&!$('rail').hidden){sidebar(false);$('toggle').focus()}
});
$('tabs').hidden=!available('tabs');
$('tabs').onclick=()=>act('tabs');
function openLink(url){if(!safe(url))return;if(api)api.open(url);else window.open(url,'_blank','noopener,noreferrer')}
function select(i){
 page.scrollTop=0;
 if(state.active===i&&!editing)return;
 const down=i>state.active;state.active=i;editing=false;save();render();enter(grid,0,down?12:-12)
}
function toggle(){page.scrollTop=0;state.simple=!state.simple;editing=false;save();render()}
$('simple').onclick=toggle;
$('clock').onclick=()=>{state.seconds=!state.seconds;save();tick()};
// Standalone fallback after native capture.
$('engines').onclick=()=>{if(available('platforms'))act('platforms');else $('query').focus()};
$('query').form.addEventListener('submit',e=>{e.preventDefault();const v=$('query').value.trim();if(!v)return;if(api?.search)api.search(v);else openLink(safe(v)||'https://www.baidu.com/s?wd='+encodeURIComponent(v))});
$('voice').hidden=!api?.voiceSearch;
$('voice').onclick=()=>api?.voiceSearch();

const quotes=['沿着山脊往前走，下一处转弯就能看见海。','在忙碌的日子里，留一点时间看天。','风从窗边经过，把一页书轻轻翻开。','今天也有一小段路，适合慢慢走。'];
function line(){$('quote').textContent='「 '+quotes[(today().getDate()+state.quotes)%quotes.length]+' 」' }
$('quote').onclick=()=>{state.quotes=(state.quotes+1)%quotes.length;save();line()};
let lunarFormat;
function tick(scheduled=false){
 clearTimeout(timer);const d=today();
 const clock=pad(d.getHours())+':'+pad(d.getMinutes())+(state.seconds?':'+pad(d.getSeconds()):'');
 if($('clock').textContent!==clock)$('clock').textContent=clock;
 if(!document.hidden)timer=setTimeout(()=>tick(true),(state.seconds?1000:60000)-Date.now()%(state.seconds?1000:60000)+5);
 if(scheduled===true&&d.getSeconds()>0&&state.seconds)return;
 paintWeather();
 let lunar='';try{lunar=(lunarFormat??=new Intl.DateTimeFormat('zh-CN-u-ca-chinese',{day:'numeric',month:'long'})).format(d)}catch{}
 $('stamp').textContent=(d.getMonth()+1)+'月'+d.getDate()+'日  星期'+'日一二三四五六'[d.getDay()]+'  '+lunar;
 if($('num')){
  $('num').textContent=d.getDate();$('month').textContent=d.getFullYear()+'年'+(d.getMonth()+1)+'月';
  $('lunar').textContent=lunar+' 周'+'日一二三四五六'[d.getDay()];
  $('week').replaceChildren(...Array.from('一二三四五六日',(t,i)=>el('i',d.getDay()===(i+1)%7?'now':'',t)))
 }
 if($('cinemaDay'))$('cinemaDay').textContent=(d.getMonth()+1)+' 月 '+d.getDate()+' 日';
 if($('restTitle')){
  const left=state.off.split(':').map(Number).reduce((h,m)=>h*60+m)-d.getHours()*60-d.getMinutes();
  $('restTitle').textContent=left>0?'距离下班':'休息时间';
  $('hours').textContent=left>0?pad(Math.floor(left/60)):'00';
  $('minutes').textContent=left>0?pad(left%60):'00';
  if(state.pay&&left<=0){
   const payday=m=>new Date(d.getFullYear(),m,Math.min(state.pay,new Date(d.getFullYear(),m+1,0).getDate()));
   let days=count(iso(payday(d.getMonth())));if(days<0)days=count(iso(payday(d.getMonth()+1)));
   $('restTitle').textContent=days?'休息时间 · 发薪还有 '+days+' 天':'今天发薪'
  }
  $('weekend').textContent=[0,6].includes(d.getDay())?'今天':6-d.getDay()+' 天';
 }
 line()
}
document.addEventListener('visibilitychange',()=>{tick();if(!document.hidden)refreshData();else cancelDrag()});
function calendar(d=today()){
 const yr=d.getFullYear(),mo=d.getMonth(),week=el('div','days');
 for(let l of '一二三四五六日')week.append(el('b','',l));
 for(let i=(new Date(yr,mo,1).getDay()+6)%7;i;i--)week.append(el('span'));
 for(let i=1;i<=new Date(yr,mo+1,0).getDate();i++)week.append(el('span',iso(new Date(yr,mo,i))===iso(today())?'today':'',i));
 let actions=el('div','row');actions.append(btn('上月',()=>calendar(new Date(yr,mo-1,1))),btn('今天',()=>calendar()),btn('下月',()=>calendar(new Date(yr,mo+1,1))));
 modal(yr+' 年 '+(mo+1)+' 月',actions,week,...state.events.filter(x=>x[1].startsWith(yr+'-'+pad(mo+1))).map(x=>el('span','',x[1]+'  '+x[0])));
}
function note(){
 const input=el('textarea');input.rows=7;input.maxLength=2500;input.placeholder='写下想记的事…';input.value=state.note;
 modal('备忘录',input,btn('保存',()=>{state.note=input.value;save();closeSheet();render()},'ok'));input.focus()
}
function count(date){
 const d=today(),ms=Date.parse(date+'T00:00:00Z')-Date.UTC(d.getFullYear(),d.getMonth(),d.getDate());return Math.round(ms/86400000)
}
function events(index=-1){
 const [name,date]=state.events[index]||['',iso(today())],n=field('text','纪念日名称',name,18),d=field('date','日期',date);
 const rows=state.events.map(([title,date],i)=>btn(title+'   '+date,()=>events(i)));
 if(index>=0)rows.push(btn('删除选中日期',()=>{state.events.splice(index,1);save();render();events()},'danger'),btn('新建日期',()=>events()));
 modal('纪念日',n,d,btn(index<0?'添加':'保存',()=>{if(!n.value.trim()||!d.value){n.focus();return}const item=[n.value.trim(),d.value];if(index<0)state.events.push(item);else state.events[index]=item;save();closeSheet();render()},'ok'),...rows);
}
function rest(){
 const t=field('time','下班时间',state.off),pay=field('number','每月发薪日',state.pay||'');
 pay.min=1;pay.max=31;
 modal('下班倒计时',el('span','','下班时间'),t,el('span','','发薪日（每月几号，可不填）'),pay,btn('完成',()=>{
  if(!t.value||!pay.checkValidity()){pay.reportValidity();return}
  state.off=t.value;state.pay=Number(pay.value);save();tick();closeSheet()
 },'ok'))
}
async function read(url,parse='json',ms=8000){
 let timer;
 try{
  return await Promise.race([fetch(url).then(async r=>{
   if([502,503,504].includes(r.status)&&url.startsWith('https://aviationweather.gov/')){
    await new Promise(done=>setTimeout(done,450));
    if(!document.hidden&&$('statusWeather')&&$('sheet').open)r=await fetch(url)
   }
   if(!r.ok)throw Error();return r[parse]()
  }),
   new Promise((_,fail)=>{timer=setTimeout(()=>fail(Error()),ms)})])
 }finally{clearTimeout(timer)}
}
const nmc='https://www.nmc.cn/rest/';
const hour=t=>pad(new Date(t).getHours())+':'+pad(new Date(t).getMinutes());
const china=t=>Date.parse(t.replace(' ','T')+'+08:00');
let checking=0,weatherAttempt=0,requestNumber=0;
function paintWeather(){
 if(!$('temp'))return;
 const w=state.weather,age=Date.now()-w?.time,valid=w&&age<86400000;
 $('temp').textContent=valid?Math.round(w.t)+'°':'＋';
 $('station').textContent=valid?w.label:'本地天气';
 $('weatherInfo').textContent=checking?'更新中…':valid?(age>7200000?'上次 ':'')+hour(w.time)+' 观测':'定位或选择城市 ›'
}
async function station(code){
 if(!/^[A-Za-z0-9_-]{1,24}$/.test(code))throw Error();
 const x=await read(nmc+'real/'+code);
 return {code,t:x.weather.temperature,label:x.station.city,time:china(x.publish_time)}
}
async function nearby(report){
 if(!navigator.geolocation?.getCurrentPosition)throw {code:4};
 const {coords}=await new Promise((ok,no)=>{
  const t=setTimeout(()=>no({code:3}),13500);
  navigator.geolocation.getCurrentPosition(p=>{clearTimeout(t);ok(p)},e=>{clearTimeout(t);no(e)},{timeout:12000,maximumAge:0})
 });
 if(!report('已定位，正在查询附近观测站…'))return;

 const a=Math.round(coords.latitude*4)/4,b=Math.round(coords.longitude*4)/4;
 const box=[Math.max(-90,a-1),Math.max(-180,b-1),Math.min(90,a+1),Math.min(180,b+1)].map(n=>n.toFixed(2)).join(',');
 const rows=await read('https://aviationweather.gov/api/data/metar?format=json&hours=2&bbox='+box,'json',12000);
 const dist=r=>Math.hypot(r.lat-a,(r.lon-b)*Math.cos(a*Math.PI/180));
 const w=rows.filter(r=>Number.isFinite(r.temp)&&r.icaoId&&Math.abs(Date.now()-r.obsTime*1000)<10800000&&Number.isFinite(dist(r))).sort((x,y)=>dist(x)-dist(y))[0];
 return {t:w.temp,label:w.icaoId,time:w.obsTime*1000}
}
async function updateWeather(source){
 const id=checking=++requestNumber;
 weatherAttempt=Date.now();paintWeather();
 const status=$('statusWeather'),locating=source===nearby;
 const report=s=>{
  if(checking!==id)return false;
  if(status?.isConnected)status.textContent=s;
  return true
 };
 report(locating?'正在定位，首次使用请允许 Soulo 访问位置…':'正在查询天气…');
 try{
  const w=await source(report);
  if(checking!==id)return;
  if(!w.label||!Number.isFinite(w.t)||Math.abs(w.t)>90||!(Math.abs(Date.now()-w.time)<10800000))throw Error();
  w.checked=Date.now();state.weather=w;save();report(w.label+' · '+w.t+'°C · '+hour(w.time)+' 观测')
 }catch(e){
  report(!locating?'暂未获取到实况，请重试或换个城市。':
   e?.code===1?(/preview/i.test(e.message)?'请在普通标签页的已应用首页使用定位，预览和无痕模式不请求权限。':'请在系统设置中允许 Soulo 使用定位，或手动选择城市。'):
   e?.code===2?'无法定位，请检查系统定位服务或手动选城市。':
   e?.code===3?'定位超时，请重试或手动选城市。':
   e?.code===4?'当前环境不支持定位，请手动选择城市。':'已定位，附近观测暂不可用，请重试或选择城市。')
 }finally{if(checking===id){checking=0;paintWeather()}}
}
function weather(){
 const info=el('p','','首次定位需授权。仅用大致范围查询附近观测站，也可手动选城市。');
 info.id='statusWeather';info.setAttribute('role','status');
 const picker=el('div','dialog-body'),w=state.weather;
 const choose=async()=>{
  picker.textContent='正在加载城市…';
  try{
   const ps=await read(nmc+'province'),p=el('select'),c=el('select'),go=btn('查看天气',()=>updateWeather(()=>station(c.value)),'ok');
   p.setAttribute('aria-label','省份');c.setAttribute('aria-label','城市');
   p.add(new Option('选择省份',''));ps.forEach(r=>p.add(new Option(r.name,r.code)));
   c.hidden=go.hidden=true;
   p.onchange=async()=>{
    const code=p.value;c.hidden=go.hidden=true;
    if(!/^A[A-Z]{2}$/.test(code))return;
    info.textContent='正在获取城市…';
    try{
     const cs=await read(nmc+'province/'+code);
     if(code!==p.value)return;
     if(!cs.length)throw Error();
     c.replaceChildren(...cs.map(r=>new Option(r.city,r.code)));
     c.hidden=go.hidden=false;info.textContent='选择城市后点「查看天气」。'
    }catch{if(code===p.value){p.value='';info.textContent='城市加载失败，请重新选择。'}}
   };
   picker.replaceChildren(p,c,go)
  }catch{picker.textContent='城市列表加载失败，请重试。'}
 };
 const pair=el('div','pair');
 pair.append(btn('选择城市',choose),btn('按网络查天气',()=>updateWeather(async()=>station((await read(nmc+'position')).code))));
 modal('天气',btn('定位获取附近天气',()=>updateWeather(nearby),'ok'),info,...(w?.code?[btn('刷新 · '+w.label,()=>updateWeather(()=>station(w.code)))]:[]),
  pair,picker,link('城市天气 · 中央气象台','https://www.nmc.cn/'),link('附近观测 · AWC','https://aviationweather.gov/'))
}
async function movieCalendar(){
 const url='https://movie.douban.com/coming',items=el('div','dialog-body','正在获取上映日期…');
 modal('电影日历',items,link('豆瓣电影 · 完整片单',url));
 try{
  const response=await fetch(url);
  if(!response.ok)throw Error();
  const body=await response.text(),links=[];
  const pattern=/<td>\s*(\d{1,2}月\d{1,2}日)\s*<\/td>\s*<td>\s*<a href="(https:\/\/movie\.douban\.com\/subject\/\d+\/)"[^>]*>([^<]+)<\/a>/g;
  for(const [,day,href,title] of body.matchAll(pattern)){
   links.push(link(day+' · '+title.trim(),href));if(links.length===16)break
  }
  if(!links.length)throw Error();
  items.replaceChildren(...links)
 }catch{items.textContent='暂时无法获取片单，可以直接打开豆瓣查看。'}
}
const boards=[
 ['百度','https://top.baidu.com/board?tab=realtime','https://www.baidu.com/s?wd='],
 ['微博','https://s.weibo.com/top/summary?cate=realtime','https://s.weibo.com/weibo?q='],
 ['抖音','https://www.douyin.com/hot','https://www.douyin.com/search/']
];
const rankings=boards.map(()=>({})),ttl=300000;
function board(items,time=Date.now()){
 if(!(Math.abs(Date.now()-time)<3600000))throw Error();
 const rows=items.filter(([n])=>typeof n==='string'&&n.trim()&&n.length<100).slice(0,30);
 if(!rows.length)throw Error();
 return {rows,time}
}
async function loadBoard(i){
 if(i===0){
  const s=await read(boards[0][1],'text'),part=s.split('s-data:')[1].split('-->')[0];
  return board(JSON.parse(part).data.cards[0].content.map(r=>[r.word,r.hotScore]))
 }
 if(i===2){
  const data=await read('https://www.iesdouyin.com/web/api/v2/hotsearch/billboard/word/');
  return board(data.word_list.map(r=>[r.word,r.hot_value]),china(data.active_time))
 }
 try{
  const page=await read('https://www.weibotop.cn/','text');
  // Read the public current-hotlist JSON as data, never execute the page.
  const marker='self.__next_f.push(',index=page.indexOf('current-hotlist',page.indexOf(marker));
  const start=page.lastIndexOf(marker,index)+marker.length;
  const feed=JSON.parse(page.slice(start,page.indexOf(')<\/script>',index)))[1];
  let result;
  JSON.parse(feed.slice(feed.indexOf(':')+1),(_,v)=>{
   if(v?.time&&v.data?.[0]?.hotindex!=null)result=board(v.data.map(r=>[r.name,r.hotindex]),Date.parse(v.time));
   return v
  });
  if(result)return result;
  throw Error()
 }catch{
  const data=await read('https://weibo.com/ajax/side/hotSearch');
  return board(data.data.realtime.map(r=>[r.word,r.num]))
 }
}
function trends(force=false){
 const list=$('hotItems'),i=hotType,cache=rankings[i];
 if(!list||editing||state.simple||document.hidden)return;
 const paint=()=>{
  if(!list.isConnected||i!==hotType)return;
  const stamp=cache.time?hour(cache.time):'';
  const refresh=btn(cache.task?'更新中':cache.error?'重试':stamp||'刷新',()=>trends(true));
  refresh.setAttribute('aria-label','刷新'+boards[i][0]+'热榜');refresh.disabled=!!cache.task;
  $('hotNav').replaceChildren(...boards.map(([name],j)=>btn(name,()=>{if(i!==j){hotType=j;trends()}},i===j?'active':'')),refresh,btn('换一批',()=>{
   const x=list.scrollLeft+list.clientWidth;
   list.scrollTo({left:x>=list.scrollWidth-1?0:x,behavior:motion.matches?'instant':'smooth'})
  }),link('全部',boards[i][1]));
  if(!cache.rows){
   delete list.orbitRows;
   list.textContent=cache.error?'暂时无法获取，请重试。':'正在读取'+boards[i][0]+'热榜…';
   return
  }
  if(list.orbitRows===cache.rows)return;
  const same=list.dataset.source===String(i),x=same?list.scrollLeft:0;
  list.dataset.source=i;list.orbitRows=cache.rows;
  list.replaceChildren(...cache.rows.map(([word,n],j)=>{
   const li=el('li'),a=link('',boards[i][2]+encodeURIComponent(word));
   a.append(el('b','',j+1),el('span','',word),el('small','',+n>=10000?Math.round(+n/10000)+'万':''));
   li.append(a);return li
  }));
  list.scrollLeft=x;if(!same)enter(list,8)
 };
 if(!cache.task&&(force||!cache.at||Date.now()-cache.at>=ttl)){
  cache.task=loadBoard(i).then(data=>Object.assign(cache,data,{at:Date.now(),error:false}))
   .catch(()=>{cache.error=true;if(Date.now()-cache.time>=3600000)delete cache.rows})
   .finally(()=>{cache.task=null})
 }
 paint();
 cache.task?.then(paint)
}
function refreshData(){
 if(document.hidden||editing||state.simple||state.active!==0)return;
 const w=state.weather;
 if(!checking&&$('temp')&&w?.code&&Date.now()-Math.max(weatherAttempt,w.checked||0)>900000)updateWeather(()=>station(w.code));
 if(!rankings[hotType].task&&Date.now()-(rankings[hotType].at||0)>=ttl)trends()
}
setInterval(refreshData,60000);
const pdfURL='https://www.ilovepdf.com/zh-cn';
const widgets={
 weather:['天气','weather','<div id="station"></div><div class="row"><b id="temp"></b>'+icon('cloud')+'</div><span id="weatherInfo"></span>',weather],
 date:['日历','paper','<span id="month"></span><strong id="num"></strong><small id="lunar"></small><span id="week"></span>',()=>calendar()],
 hot:['热搜榜','hot','<nav id="hotNav"></nav><ol id="hotItems"></ol>',null,true],
 count:['纪念日','counter','',()=>events()],
 tools:['媒体工具箱','tools','<strong>媒体工具箱</strong>',null],
 memo:['备忘录','memo','<strong class="bar">备忘录</strong><span id="excerpt"></span>',note],
 pdf:['PDF 工具','pdf',icon('pdf')+'<b>PDF 转换</b><span>合并 · 拆分</span>',()=>openLink(tile({id:'pdfLink',url:pdfURL}).url)],
 rest:['下班倒计时','rest','<strong id="restTitle"></strong>'+icon('cup')+'<span><em>小时<b id="hours"></b></em><em>分钟<b id="minutes"></b></em><em>周末<b id="weekend"></b></em></span>',rest,true],
 film:['电影日历','cinema',icon('film')+'<strong id="cinemaDay"></strong><span>电影日历 · 即将上映 ›</span>',movieCalendar],
 folder:['影音','folder','',()=>modal('影音',...videos.map(([name,url],i)=>{const t=tile({id:'v'+i,name,url});return link(t.name,t.url)}))]
};
const videos=[['哔哩哔哩','https://www.bilibili.com/','#eb6e91'],['爱奇艺','https://www.iqiyi.com/','#20b853'],['腾讯视频','https://v.qq.com/','#1b8cce'],['优酷','https://www.youku.com/','#2074f5']];
const tools=[['视频转换','convert','video-converter.com','#bdaaff'],['视频剪切','cut','online-video-cutter.com','#ffae9f'],['音频转换','wave','online-audio-converter.com','#78e7da'],['音频剪切','trim','mp3cut.net','#ffcc79']];
const actions=[['wallpaper','壁纸','wall','#087f98'],['extensions','扩展管理','box','#6c7493'],['bookmarks','书签','bookmark','#fdad21'],['history','历史','history','#188ed4'],['settings','设置','gear','#626e81']];
function guide(){
 modal('桌面指南',
  el('p','','点左上角展开或收起分组。点齿轮调整桌面。用「＋」添加分组、网站和文件夹。'),
  el('p','','长按图标或卡片打开菜单，按住移动即可排序。分组菜单里的叶子可切换极简模式。'),
  el('p','','点时钟切换显示方式，点日期翻看日历。备忘录、纪念日和桌面排列保存在本机。'),
  btn('编辑与排序',startEdit),btn('添加网站',()=>editSite()),btn('桌面设置',preferences))
}
const special={metaso:'秘塔 AI'};
// Offline icon fallbacks.
const badges={
 稿定设计:'M4 4h16v16H4z M9 15l6-6M10 9h5v5',
 WorkBuddy:'M2 6l4 12h2l4-9 4 9h2l4-12',
 天猫:'M3 19V6l5 3h8l5-3v13M7 14h2m6 0h2',
 京东:'M9 5v10a3.4 3.4 0 0 1-6.8 0M13 5h2a7 7 0 0 1 0 14h-2z',
 MDN:'M2 17l5-10v10l5-10v10l5-10v10h5',
 CodePen:'M2 9l10-7 10 7v6l-10 7-10-7zM2 9l10 7 10-7M2 15l10-7 10 7M12 2v6m0 8v6',
 Figma:'M12 2h-3a3.4 3.4 0 1 0 0 6.8h6a3.4 3.4 0 1 0 0-6.8h-3v16.7a3.4 3.4 0 1 1-3-3.3h3M9 8.8a3.3 3.3 0 1 0 0 6.6M12 12a3.3 3.3 0 1 0 6.6 0 3.3 3.3 0 1 0-6.6 0',
 Dribbble:'M2 12a10 10 0 1 0 20 0 10 10 0 1 0-20 0M7 3q7 7 10 17M2 11q12 0 17-6M5 19q6-9 17-6',
 花瓣:'M12 12C0 12 3 2 9 5c0-5 10-4 6 5 9-6 11 6 3 6 3 7-9 9-6-4-3 11-14 3 0 0',
 Behance:'M2 6h5a3 3 0 0 1 0 6H2h6a3 3 0 0 1 0 6H2z M14 14h8a4 4 0 1 0-1 3M16 6h4',
 Unsplash:'M10 3h4v4h-4zM3 12h5v4h8v-4h5v9H3z',
 站酷:'M3 8h8l-8 9h8M21 9a5 5 0 1 0 0 7',
 腾讯文档:paths.pdf,飞书:'M2 10l19-7-5 18-5-7-9-4M11 14L21 3',
 即梦AI:paths.ai,产品猎人:'M4 20V4h9a6 6 0 1 1 0 12H4'
};
const local='taobao jd baidu xiaohongshu douyin doubao qianwen github juejin stackoverflow zhihu deepseek kimi bilibili iqiyi netease_music youku'.split(' ');
const names={DeepSeek:"deepseek",'通义千问':'qianwen','千问':'qianwen','秘塔 AI':'metaso','携程网':'ctrip','豆包':'doubao','微信读书':'weread','爱奇艺':'iqiyi','腾讯视频':'v-qq','优酷':'youku','开源中国':'oschina','少数派':'sspai','36氪':'kr36','虎嗅':'huxiu','文心':'baiduai','全历史':'allhistory','下厨房':'cook','网易云音乐':'netease_music'};
const custom={'WorkBuddy':'assets.workbuddy.cn/web/workbuddy/1897212bfc74ae5be048724b8c0e4a6cce95205b/assets/logo.svg','即梦AI':'lf3-lv-buz.vlabstatic.com/obj/image-lvweb-buz/common/images/dreamina-v1.ico','腾讯文档':'docs.idqqimg.com/tim/docs/desktop/favicon.ico','站酷':'public-static.zcool.com.cn/git_z/z/site/favicon.ico'};
const site='https://soulo.dkluge.com/';
function brand(name,host){
 const domain=host.replace(/^www\./,'');
 if(name==='天猫'||name==='京东')return [];
 const id=names[name]||domain.split('.')[0];
 const path=({chatgpt:'images/source-icons/chatgpt.com',producthunt:'images/source-icons/producthunt.com',douban:'images/movie-icons/site-movie-douban-com',iqiyi:'images/movie-icons/site-iqiyi-com','v-qq':'images/movie-icons/site-v-qq-com',youku:'favicons/search.youku.com',deepseek:'favicons/deepseek.com'})[id];
 const img=path||((names[name]&&id!=='netease_music'||['v2ex','tinypng'].includes(id))?'images/directory-icons/'+id:local.includes(id)&&id!=='netease_music'?'favicons/'+domain:'');
 return [local.includes(id)&&api?.image?.('icon_'+id),img&&site+img+'.png',custom[name]&&'https://'+custom[name],host&&!['CodePen','Behance','Dribbble','稿定设计','花瓣'].includes(name)&&'https://'+host+'/favicon.ico']
}
function logo(box,label,urls,name){
 const badge=Object.hasOwn(badges,name)?badges[name]:null;
 const options=[...new Set((urls||[]).filter(u=>u&&/^(https:|data:image\/|soulo-asset:)/i.test(u)))];
 box.classList.add('site');
 if(badge)box.innerHTML='<svg aria-hidden="true" viewBox="0 0 24 24"><path d="'+badge+'"/></svg>';
 else if(!options.length)box.textContent=label;
 else box.innerHTML=icon('link');
 if(!options.length)return;
 const im=el('img');im.alt='';im.referrerPolicy='no-referrer';im.decoding='async';im.draggable=false;
 im.onload=()=>{if(im.naturalWidth<56)im.style.padding='15%';box.replaceChildren(im)};
 im.onerror=()=>{if(!box.isConnected)return;if(options.length)im.src=options.shift();else if(!badge)box.textContent=label};
 im.src=options.shift()
}
function sources(o){
 if(!o.url)return [];
 const host=new URL(o.url).hostname;
 // Keep custom addresses private. Only request extra icons for known built-in hosts.
 const row=known.get(host);
 return [o.img,...(row?brand(row,host):[])]
}
const known=new Map(shelves.flatMap(s=>s.split('|').map(row=>{
 const [n,,,host]=row.split(' ');return [host,special[n]||n]
})));
function tile(o){
 const change=state.edits?.[state.active]?.[o.id];
 if(!change)return o;
 if(safe(change.url)&&change.url!==o.url)o={id:o.id,url:change.url,color:'#326379'};
 if(change.mark)o={...o,mark:change.mark,glyph:null,img:null,icons:[],color:change.color};
 o.name=change.name||o.name;
 return o
}
function entries(){
 const i=state.active,ctx=api?.getContext?.()||{},list=[];
 if(i===0)for(const [id,[name]] of Object.entries(widgets))list.push({id,name,widget:true});
 (shelves[i]||'').split('|').filter(Boolean).forEach((row,index)=>{
  const [n,logo,col,host]=row.split(' '),name=special[n]||n;
  list.push({id:'l'+index,name,logo,color:'#'+col,url:'https://'+host+'/',icons:brand(name,host)})
 });
 if(i===0){
  for(const [id,name,glyph,color] of actions){
   if(id==='extensions')list.push({id:'office',name:'千问办公',glyph:'pdf',color:'#6763c6',fn:()=>modal('千问办公',link('打开千问','https://www.qianwen.com/'),link('腾讯文档','https://docs.qq.com/'),link('飞书','https://www.feishu.cn/'))});
   if(id==='history')list.push({id:'guide',name:'桌面指南',glyph:'guide',color:'#995e42',fn:guide});
   if(!ctx.actions||ctx.actions.includes(id))list.push({id,name,glyph,color,fn:()=>{
    if(id==='wallpaper'&&available(id))useAppWallpaper();
    act(id)
   }})
  }
  const links=ctx.quickLinks||[];
  links.forEach((l,j)=>{const url=safe(l.url);if(url)list.push({id:'q'+(l.id||url),name:l.title||new URL(url).hostname,url,img:l.favicon,color:'#275071'})});
 }
 for(const l of state.links[i]||[])if(Array.isArray(l.children)||safe(l.url))list.push(l);
 const order=state.order[i]||[],rank=id=>{let n=order.indexOf(id);return n<0?order.length:n};
 if(!order.length&&i===0){
  const sites=list.splice(Object.keys(widgets).length,8);
  list.splice(2,0,...sites.slice(0,4));
  list.splice(9,0,...sites.slice(4))
 }
 return list.sort((a,b)=>rank(a.id)-rank(b.id)).map(o=>o.widget||o.id.startsWith('u')?o:tile(o));
}
function cards(){
 const hidden=state.hide[state.active]||[];
 return entries().filter(o=>!hidden.includes(o.id))
}
function renderSlot(o){
 const w=o.widget?widgets[o.id]:null;
 const slot=el(o.url&&!editing?'a':w&&!w[3]&&!editing?'section':'button','slot'+(w?' widget':'')+(w?.[4]?' wide':''));
 if(o.url&&!editing)slot.href=o.url;
 slot.dataset.id=o.id;slot.setAttribute('aria-label',o.name);
 const face=el(w&&!w[3]?'div':'span','face '+(w?w[1]:''));
 slot.append(face,el('span','caption',o.name));
 if(w){
  face.innerHTML=w[2];
  if(o.id==='pdf')face.querySelector('b').textContent=tile({id:'pdfLink',name:'PDF 转换'}).name;
  if(o.id==='memo')face.lastElementChild.textContent=state.note||'轻点写下第一条备忘…';
  if(o.id==='count'){
   for(const [n,d] of state.events.slice(0,3)){
    const r=el('span','row'),value=el('span');value.append(el('b','',Math.abs(count(d))),' 天');r.append(el('span','',n),value);face.append(r)
   }
   if(state.events.length<3)face.append(el('span','','＋ 添加纪念日'))
  }
  if(o.id==='tools')for(const [label,glyph,host,color] of tools){
   const tool=tile({id:glyph,name:label,url:'https://'+host+'/cn/'});
   const a=editing?el('span'):link('',tool.url);a.className='tool';a.dataset.tool=glyph;a.style.setProperty('--tone',color);a.innerHTML=icon(glyph);a.append(tool.name);face.append(a)
  }
  if(o.id==='folder')for(const [i,[name,href,color]] of videos.entries()){
   const {name:label,url}=tile({id:'v'+i,name,url:href});
   const cell=el('i');cell.style.background=color;cell.dataset.tool='v'+i;logo(cell,Array.from(label)[0],url===href?brand(name,new URL(url).hostname):sources({url}));face.append(cell)
  }
 }else{
  face.style.setProperty('--paint',o.color||'#35669b');
  if(o.children){
   face.classList.add('stack');
   for(const c of o.children.slice(0,4)){
    const cell=el('i');cell.style.position='relative';cell.style.overflow='hidden';
    if(c.mark){cell.textContent=c.mark;cell.style.background=c.color}else logo(cell,Array.from(c.name)[0],sources(c),c.name);face.append(cell)
   }
   if(!o.children.length)face.innerHTML=icon('plus');
   if(!editing)slot.onclick=()=>showFolder(o)
  }else if(o.glyph)face.innerHTML=icon(o.glyph);
  else{
   const label=o.mark||o.logo||Array.from(o.name)[0];
   if(label.length>=3)face.style.fontSize='min(3vw,15px)';
   if(o.mark){face.textContent=label;face.style.whiteSpace='nowrap'}else logo(face,label,o.icons||sources(o),o.name)
  }
 }
 if(!editing&&(o.fn||w?.[3]))slot.onclick=o.fn||w[3];
 return slot
}
function arrange(){
 const grid=$('grid'),width=grid.clientWidth-12;if(width<=0)return;
 const gap=parseFloat(getComputedStyle(grid).columnGap),layout=width+'|'+gap+'|'+state.compact;
 if(grid.dataset.layout===layout)return;grid.dataset.layout=layout;
 const cols=!state.compact&&width<448?4:Math.max(4,Math.min(14,Math.floor((width+gap)/(state.compact?69:79))));
 const size=(width-(cols-1)*gap)/cols;
 grid.style.setProperty('--cols',cols);
 grid.style.setProperty('--row',Math.round(Math.min(94,Math.max(74,size+17)))+'px');
}
function render(){
 cancelDrag();
 document.body.classList.toggle('simple',state.simple);
 showRail();
 document.body.classList.toggle('editing',editing);
 $('editBar').hidden=!editing;$('art').dataset.skin=state.theme;
 $('groups').replaceChildren(...state.groups.map(([label,glyph],i)=>{
  const b=btn('',()=>select(i));b.innerHTML=icon(glyph);b.append(el('span','',label));b.setAttribute('aria-current',String(i===state.active));return b
 }));
 const add=btn('',()=>editGroup());add.setAttribute('aria-label','添加分组');add.innerHTML=icon('plus');$('groups').append(add);
 const items=cards();
 if(!editing)items.push({id:'add',name:'添加',glyph:'plus',color:'#ffffff19',fn:()=>pickAdd()});
 document.body.classList.toggle('compact',!!state.compact);
 $('grid').replaceChildren(...items.map(renderSlot));arrange();tick();
 if(!state.simple&&!editing){trends();refreshData()}
}
function pickAdd(){
 const nodes=[btn('添加网站',()=>editSite()),btn('添加文件夹',()=>editFolder()),btn('添加分组',()=>editGroup())];
 if(available('quickLinks'))nodes.push(shortcut('quickLinks','管理首页快捷链接'));
 nodes.push(btn('显示或隐藏项目',visibility));modal('添加',...nodes)
}
function editGroup(index=-1){
 const n=field('text','分组名称',state.groups[index]?.[0]||'',8);
 function commit(){
  const v=n.value.trim();if(!v){n.focus();return}if(state.groups.some(([name],i)=>name===v&&i!==index)){n.setCustomValidity('分组已存在');n.reportValidity();n.oninput=()=>n.setCustomValidity('');return}if(index<0)state.groups.push([v,'box']);else state.groups[index][0]=v;
  closeSheet();select(index<0?state.groups.length-1:index)
 }
 const nodes=[n,btn('保存',commit,'ok')];
 if(index>=defaults.groups.length)nodes.push(btn('删除分组',()=>{
  modal('删除这个分组？',el('p','','其中的自定义网站也会删除。'),btn('确认删除',()=>{
   state.groups.splice(index,1);
   for(const map of [state.links,state.hide,state.order,state.edits||{}]){
    for(let i=index;i<state.groups.length;i++)map[i]=map[i+1]||(map===state.edits?{}:[]);
    delete map[state.groups.length]
   }
   closeSheet();select(0)
  },'danger'))
 },'danger'));
 modal(index<0?'添加分组':'编辑分组',...nodes);n.focus()
}
function showFolder(folder){
 const rows=folder.children.filter(c=>safe(c.url)).map(c=>{
  const row=el('div','row');row.append(link(c.name,c.url),btn('编辑',()=>editSite(c,folder)));return row
 });
 modal(folder.name,...rows,btn('添加网站',()=>editSite(null,folder),'ok'),btn('编辑文件夹',()=>editFolder(folder)))
}
function removeLink(item,parent){
 const list=parent?parent.children:state.links[state.active];
 const i=list.findIndex(v=>v.id===item.id);if(i<0)return;
 list.splice(i,1);
 if(!parent)for(const map of [state.order,state.hide])map[state.active]=(map[state.active]||[]).filter(id=>id!==item.id)
}
function moveLink(item,parent){
 const choices=state.groups.flatMap(([label],i)=>{
  const into=folder=>{
   removeLink(item,parent);
   const dest=folder?folder.children:(state.links[i]??=[]);
   dest.push(item);save();closeSheet();render()
  };
  const targets=parent||i!==state.active?[btn(label,()=>into())]:[];
  if(!item.children)for(const folder of state.links[i]||[]){
   if(folder.children&&folder!==parent)targets.push(btn(label+' / '+folder.name,()=>into(folder)))
  }
  return targets
 });
 modal('移动到',...choices)
}
function editFolder(item){
 const name=field('text','文件夹名称',item?.name||'',20);
 const nodes=[name,btn('保存',()=>{
  if(!name.value.trim()){name.focus();return}
  const folder=item||{id:'u'+Date.now().toString(36)+Math.random().toString(36).slice(2,6),children:[]};folder.name=name.value.trim();
  if(!item)(state.links[state.active]??=[]).push(folder);
  save();render();showFolder(folder)
 },'ok')];
 if(item)nodes.push(btn('移动到分组',()=>moveLink(item)),btn('删除文件夹',()=>modal('删除文件夹？',el('p','','文件夹内的网站也会删除。'),btn('确认删除',()=>{removeLink(item);save();closeSheet();render()},'danger')),'danger'));
 modal(item?'编辑文件夹':'添加文件夹',...nodes);name.focus()
}
function monogram(item){
 const mark=field('text','图标文字或表情（留空自动）',item?.mark||'',16);
 const color=field('color','图标底色',item?.color||'#386b96');
 const row=el('label','','文字图标底色');row.append(color);
 return {nodes:[mark,row],read:()=>({mark:Array.from(new Intl.Segmenter().segment(mark.value.trim()),s=>s.segment).slice(0,2).join(''),color:color.value})}
}
function editSite(item,parent){
 const name=field('text','网站名称',item?.name||'',24),url=field('url','网址',item?.url||'',1900);
 const hint=el('span'),style=monogram(item);
 const commit=()=>{
  const v=url.value.trim(),dest=safe(v.includes(':')?v:'https://'+v);
  if(!dest){hint.textContent='请填写有效的网页地址';url.focus();return}
  const record=item||{id:'u'+Date.now().toString(36)+Math.random().toString(36).slice(2,6),color:'#247b8c'};record.name=name.value.trim()||new URL(dest).hostname;record.url=dest;Object.assign(record,style.read());
  if(!item)(parent?parent.children:(state.links[state.active]??=[])).push(record);
  save();render();if(parent)showFolder(parent);else closeSheet()
 };
 const nodes=[name,url,...style.nodes,hint,btn('保存',commit,'ok')];
 if(item)nodes.push(btn('移动到分组或文件夹',()=>moveLink(item,parent)),btn('删除网站',()=>{removeLink(item,parent);save();render();if(parent)showFolder(parent);else closeSheet()},'danger'));
 modal(item?'编辑网站':'添加网站',...nodes);name.focus()
}
function check(text,on,fn){
 const label=el('label','',text),input=el('input');input.type='checkbox';input.checked=on;
 input.onchange=()=>fn(input.checked);label.append(input);return label
}
function visibility(){
 const hidden=new Set(state.hide[state.active]||[]);
 const rows=entries().map(o=>check(o.name,!hidden.has(o.id),v=>{if(v)hidden.delete(o.id);else hidden.add(o.id);state.hide[state.active]=[...hidden];save();render()}));
 modal('显示项目',...rows,btn('完成',closeSheet,'ok'))
}
function startEdit(){closeSheet();editing=true;render()}
$('finish').onclick=()=>{editing=false;render()};
function useAppWallpaper(){state.theme='wall';save();render()}
$('prefs').onclick=preferences;
function preferences(){
 const skins=el('div','pair skins');
 for(const [k,label] of [['sun','落日'],['night','夜色'],['wall','当前壁纸']]){
  skins.append(btn(label,()=>{state.theme=k;save();render();closeSheet()},state.theme===k?'ok':''))
 }
 if(available('wallpaper'))skins.append(btn('更换壁纸',()=>{useAppWallpaper();act('wallpaper')}));
 const native=el('div','pair');
 for(const [id,title] of [['platforms','平台管理'],['quickLinks','快捷链接'],['extensions','脚本与扩展'],['settings','Soulo 设置']]){
  if(available(id))native.append(shortcut(id,title))
 }
 const layout=el('div','pair');layout.append(
  btn('编辑与排序',startEdit),btn('显示或隐藏项目',visibility),btn('编辑当前分组',()=>editGroup(state.active)),btn('添加网站',()=>editSite()));
 modal('桌面设置',skins,layout,...(native.childElementCount?[native]:[]),
  check('显示侧栏',!!state.rail,sidebar),check('极简模式',state.simple,()=>{toggle();closeSheet()}),check('紧凑布局',!!state.compact,on=>{state.compact=on;save();render()}),
  check('显示秒数',state.seconds,on=>{state.seconds=on;save();tick()}))
}
const grid=$('grid');
function reorder(from,to,origin){
 if(from===to)return;
 const nodes=Array.from(grid.children).filter(n=>n.dataset.id!=='add'),list=nodes.map(n=>n.dataset.id),i=list.indexOf(from),j=list.indexOf(to);
 if(i<0||j<0)return;list.splice(i,1);list.splice(j,0,from);state.order[state.active]=list;save();
 const before=motion.matches?null:nodes.map(n=>n.getBoundingClientRect());
 if(before&&origin)before[i]=origin;
 grid.insertBefore(nodes[i],i<j?nodes[j].nextSibling:nodes[j]);
 if(before)nodes.map(n=>n.getBoundingClientRect()).forEach((r,k)=>{
  const x=before[k].x-r.x,y=before[k].y-r.y;
  if((x||y)&&r.bottom>0&&r.top<innerHeight)enter(nodes[k],x,y)
 })
}
function editTile(item,extra=[],tool=false){
 const changes=((state.edits??={})[state.active]??={}),id=item.id;
 const name=field('text','名称',item.name,tool?Math.max(item.name.length,4):24),url=field('url','网址',item.url||'',1900);
 const style=monogram(item),hint=el('span');
 const done=()=>{save();render();closeSheet()};
 const nodes=[name,...(item.url?[url]:[el('span','','保留原有功能')]),...(tool?[]:style.nodes),hint,btn('保存',()=>{
  const n=name.value.trim(),v=url.value.trim();
  if(!n||tool&&n!==item.name&&Array.from(n).length>4){hint.textContent=tool?'请输入 1 到 4 个字':'请填写名称';name.focus();return}
  const dest=item.url?safe(v.includes(':')?v:'https://'+v):'';
  if(item.url&&!dest){hint.textContent='请填写有效的网址';url.focus();return}
  const change={name:n,url:dest,...(tool?{}:style.read())};
  const old=changes[id];changes[id]=change;
  if(save()){render();closeSheet()}else{changes[id]=old;hint.textContent='内容过多，未保存'}
 },'ok')];
 if(changes[id])nodes.push(btn('恢复默认',()=>{delete changes[id];done()}));
 modal('编辑'+(tool?'工具':'图标'),...nodes,...extra)
}
function editItem(id,tool){
 const item=cards().find(o=>o.id===id);if(!item)return;
 if(id.startsWith('u')){if(item.children)editFolder(item);else editSite(item);return}
 const hide=btn('隐藏',()=>hideItem(id));
 if(!item.widget)return editTile(item,[hide]);
 const rows=[];
 if(id==='tools'||id==='folder'){
  for(const [n,key,host] of id==='tools'?tools:videos.map(([n,url],i)=>[n,'v'+i,url])){
   const entry=tile({id:key,name:n,url:id==='tools'?'https://'+host+'/cn/':host});
   if(key===tool)return editTile(entry,[],true);
   rows.push(btn('编辑 · '+entry.name,()=>editTile(entry,[],true)))
  }
 }else if(id==='hot'){
  boards.forEach(([n],i)=>rows.push(btn('默认显示'+n,()=>{state.board=hotType=i;save();closeSheet();render()},i===hotType?'ok':'')))
 }else if(id==='pdf'){
  return editTile(tile({id:'pdfLink',name:'PDF 转换',url:pdfURL}),[hide],true)
 }else rows.push(btn('打开'+item.name,widgets[id][3],'ok'));
 modal(item.name,...rows,hide)
}
const quick=$('quick');
function hideItem(id){
 const hidden=state.hide[state.active]??=[];
 if(!hidden.includes(id))hidden.push(id);
 save();closeSheet();render()
}
function menu(d){
 const id=d.from.dataset.id,item=cards().find(o=>o.id===id);
 if(!item)return;
 const anchor=d.toolNode||d.from,r=anchor.getBoundingClientRect();
 quick.replaceChildren();
 const add=(title,glyph,fn,danger)=>{
  const b=btn(title,()=>{dismissMenu();fn()},danger?'danger':'');
  b.insertAdjacentHTML('afterbegin',icon(glyph));quick.append(b)
 };
 const own=id.startsWith('u');
 add(d.tool?'编辑工具':item.children?'编辑文件夹':item.widget?'卡片设置':'编辑图标','pen',()=>editItem(id,d.tool));
 if(own)add('移动到…','box',()=>moveLink(item));
 if(id.startsWith('q')&&available('quickLinks'))add('管理快捷链接','link',()=>act('quickLinks'));
 add('调整布局','sort',startEdit);
 if(!own)add(d.tool?'隐藏整个卡片':'隐藏','hide',()=>hideItem(id),true);
 else add('删除','close',()=>modal('确认删除？',el('p','',item.children?'文件夹内的网站也会删除。':item.name),btn('删除',()=>{removeLink(item);save();closeSheet();render()},'danger')),true);
 quick.setAttribute('aria-label',item.name);
 quick.open=true;
 const h=quick.offsetHeight,w=quick.offsetWidth,x=Math.max(10,Math.min(innerWidth-w-10,r.left+r.width/2-w/2));
 const below=r.bottom+10,above=r.top-10-h,up=below+h>innerHeight-18&&r.top>innerHeight-r.bottom;
 const y=Math.max(10,Math.min(innerHeight-h-12,up?above:below));
 quick.style.left=x+'px';quick.style.top=y+'px';
 quick.style.transformOrigin=(r.left+r.width/2-x)+'px '+(up?'bottom':'top');
 if(!motion.matches)quick.animate([{opacity:0,transform:'scale(.94)'},{opacity:1,transform:'none'}],{duration:150,easing:'ease-out'})
}
function commitMenu(){
 if(!quick.open)return;
 quick.open=false;quick.showModal();api?.setChrome?.({modalOpen:true})
}
function dismissMenu(){
 if(!quick.open)return;
 quick.close();api?.setChrome?.({modalOpen:false})
}
quick.onclick=e=>{if(e.target===quick)dismissMenu()};
quick.oncancel=dismissMenu;
window.addEventListener('resize',()=>{cancelDrag();dismissMenu()});
function beginDrag(e,p){
 const from=e.target.closest('.slot');
 if(!from||from.dataset.id==='add'||drag)return;
 const toolNode=e.target.closest('[data-tool]');
 const d=drag={from,toolNode,tool:toolNode?.dataset.tool,x:p.clientX,y:p.clientY,top:page.scrollTop};
 const touch=!!e.touches;
 const hold=()=>{
  if(page.scrollTop!==d.top)return cancelDrag();
  d.held=true;from.classList.add('lift');
  if(touch){
   page.style.overflow='hidden';
   grid.addEventListener('touchmove',lock,{passive:false})
  }
  if(!editing){document.dispatchEvent(new Event('soulo:link-drag'));menu(d)}
 };
 d.timer=setTimeout(hold,editing?180:350)
}
function lock(e){if(e.cancelable)e.preventDefault()}
function place(d){
 d.frame=0;
 const {px,py,from}=d;
 const dy=py<page.offsetTop+44?-10:py>innerHeight-52?10:0;
 const top=page.scrollTop;if(dy)page.scrollTop+=dy;
 const target=document.elementFromPoint(px,py)?.closest('#grid .slot:not([data-id=add])');
 if(d.target!==target){
  d.target?.classList.remove('target');d.target=target;target?.classList.add('target')
 }
 from.style.transform='translate3d('+(px-d.x)+'px,'+(py-d.y+page.scrollTop-d.top)+'px,0) scale(1.04)';
 if(dy&&top!==page.scrollTop&&drag===d)d.frame=requestAnimationFrame(()=>place(d))
}
function moveDrag(p){
 const d=drag;if(!d)return;
 const dist=Math.hypot(p.clientX-d.x,p.clientY-d.y);
 if(!d.held){if(dist>7)cancelDrag();return}
 if(!d.moved&&dist<9)return;
 if(!d.moved)quick.open=false;
 d.moved=true;d.px=p.clientX;d.py=p.clientY;
 if(!d.frame)d.frame=requestAnimationFrame(()=>place(d))
}
function cancelDrag(keep){
 const d=drag;if(!d)return;drag=null;
 clearTimeout(d.timer);cancelAnimationFrame(d.frame);
 if(!d.held)return;
 if(keep!==true)quick.open=false;
 grid.removeEventListener('touchmove',lock);page.style.overflow='';
 d.from.classList.remove('lift');d.from.style.transform='';
 d.target?.classList.remove('target')
}
// Native links run in capture.
let release;
function allowTap(){clearTimeout(release);delete grid.dataset.souloHeldItem}
function blockTap(){grid.dataset.souloHeldItem='';clearTimeout(release);release=setTimeout(allowTap,500)}
function drop(){
 const d=drag;
 if(!d?.held){cancelDrag();if(d&&editing){blockTap();editItem(d.from.dataset.id,d.tool)}return}
 blockTap();
 if(d.moved){cancelAnimationFrame(d.frame);place(d);d.origin=d.from.getBoundingClientRect()}
 cancelDrag(!d.moved);
 if(!d.moved){if(editing)editItem(d.from.dataset.id,d.tool);else commitMenu()}
 else if(d.target)reorder(d.from.dataset.id,d.target.dataset.id,d.origin)
}
// WKWebView can send the release click to the new dialog backdrop or even
// one of its buttons. A fresh press must work immediately, including outside.
function ignoreRelease(e){
 if(grid.hasAttribute('data-soulo-held-item')&&e.detail){e.preventDefault();e.stopImmediatePropagation()}
}
grid.addEventListener('click',ignoreRelease,true);
quick.addEventListener('click',ignoreRelease,true);
quick.addEventListener('pointerdown',allowTap,true);
quick.addEventListener('touchstart',allowTap,{capture:true,passive:true});
grid.addEventListener('touchstart',e=>{
 allowTap();if(e.touches.length===1)beginDrag(e,e.touches[0]);else cancelDrag()
},{passive:true});
grid.addEventListener('touchmove',e=>{
 if(e.touches.length===1)moveDrag(e.touches[0]);else cancelDrag()
},{passive:true});
grid.addEventListener('touchend',e=>{
 // Stop the compatibility click before the new dialog can receive it.
 if(drag&&(drag.held||editing)&&e.cancelable)e.preventDefault();
 drop()
},{passive:false});
grid.addEventListener('touchcancel',cancelDrag,{passive:true});
grid.addEventListener('pointerdown',e=>{
 if(e.pointerType==='touch'||e.button!==0)return;
 allowTap();beginDrag(e,e)
});
window.addEventListener('pointermove',e=>{if(e.pointerType!=='touch')moveDrag(e)});
window.addEventListener('pointerup',e=>{if(e.pointerType!=='touch')drop()});
window.addEventListener('pointercancel',e=>{if(e.pointerType!=='touch')cancelDrag()});
grid.addEventListener('dragstart',e=>e.preventDefault());
grid.addEventListener('contextmenu',e=>{
 const from=e.target.closest('.slot');if(!from||from.dataset.id==='add')return;
 e.preventDefault();if(drag||editing||quick.open)return;
 const toolNode=e.target.closest('[data-tool]');menu({from,toolNode,tool:toolNode?.dataset.tool});commitMenu()
});
window.addEventListener('blur',cancelDrag);
// Sync native search geometry once at rest.
page.addEventListener('scrollend',()=>window.dispatchEvent(new Event('scroll')));
grid.addEventListener('keydown',e=>{
 if(!editing)return;const id=e.target.closest('.slot')?.dataset.id;if(!id)return;
 if(e.key==='Enter'||e.key===' '){e.preventDefault();editItem(id)}
 if(e.key==='ArrowLeft'||e.key==='ArrowRight'){
  e.preventDefault();const ids=cards().map(o=>o.id);reorder(id,ids[ids.indexOf(id)+(e.key==='ArrowLeft'?-1:1)]);
  [...grid.children].find(n=>n.dataset.id===id)?.focus()
 }
});
$('stamp').onclick=()=>calendar();
if(window.ResizeObserver)new ResizeObserver(arrange).observe(page);
else window.addEventListener('resize',arrange);
function contextKey(){
 const c=api?.getContext?.()||{};
 return JSON.stringify([c.actions,c.quickLinks?.map(l=>[l.id,l.title,l.url,l.favicon])])
}
let lastContext=contextKey();
document.addEventListener('soulo:contextchange',()=>{
 const k=contextKey();if(k===lastContext||drag||editing)return;
 lastContext=k;$('tabs').hidden=!available('tabs');render()
});
render();
})();

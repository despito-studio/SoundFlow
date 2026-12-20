import { Innertube, Platform, Log } from 'youtubei.js/web';
import vm from 'node:vm';
import { feedQueries, diverseTracks } from './feed-selection.mjs';
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import { randomUUID } from 'node:crypto';
import { fileURLToPath } from 'node:url';

export const MAX_REQUEST_BYTES = 4 * 1024 * 1024;
export const MAX_RESPONSE_BYTES = 16 * 1024 * 1024;
const MAX_MEDIA_BYTES = 512 * 1024 * 1024;
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
const SC_HEADERS = { 'user-agent': UA, origin: 'https://soundcloud.com', referer: 'https://soundcloud.com/' };
const NETWORK_DOMAINS = ['youtube.com','youtu.be','googlevideo.com','ytimg.com','google.com','googleapis.com','ggpht.com','soundcloud.com','sndcdn.com','soundcloud.cloud','spotify.com','scdn.co'];
const GENRES = { lofi:'lofi hip hop chill beats', synthwave:'synthwave retrowave electronic', phonk:'drift phonk bass', deephouse:'deep house vocal chill', rock:'classic rock modern rock', gaming:'gaming music NCS', ambient:'ambient relaxation peaceful', ua:'українська музика інді' };
Log.setLevel(Log.Level.NONE);
// Only the extracted player function runs here, with no Node bindings or dynamic code generation.
Platform.shim.eval = data => vm.runInNewContext(`(()=>{${data.output}})()`, Object.create(null), {
  timeout: 2000, contextCodeGeneration: { strings: false, wasm: false }
});

export class ProviderError extends Error {
  constructor(message, code='provider_error') { super(message); this.code=code; }
}
const invalid = message => { throw new ProviderError(message,'invalid_request'); };
export function cleanError(error) {
  return String(error?.message || error || 'Медіасервіс недоступний.').replace(/https?:\/\/[^\s"']+/g,'[provider URL]').replace(/[\x00-\x1f]/g,' ').slice(0,500);
}
function text(value, max=500) { return typeof value==='string' ? value.trim().slice(0,max) : ''; }
function number(value, fallback=0) { return Number.isFinite(Number(value)) ? Number(value) : fallback; }
function limit(value, fallback=16,max=40) { return Math.max(1,Math.min(max,Math.trunc(number(value,fallback)))); }
function domain(host,name) { return host===name || host.endsWith(`.${name}`); }
function networkURL(value) {
  const url=new URL(value);
  if(url.protocol!=='https:' || url.username || url.password || (url.port && url.port!=='443') || !NETWORK_DOMAINS.some(d=>domain(url.hostname,d))) invalid('Недозволена адреса медіасервісу.');
  return url;
}
async function providerFetch(input, init={}) {
  let url=networkURL(input instanceof Request ? input.url : String(input));
  const signal=AbortSignal.any([AbortSignal.timeout(30000), ...(init.signal ? [init.signal] : [])]);
  // Explicit redirects keep a provider response from accessing arbitrary local/network addresses.
  let requestInit={...(input instanceof Request ? {method:input.method,headers:input.headers,body:input.body,duplex:'half'} : {}),...init,signal,redirect:'manual'};
  for(let hop=0;hop<5;hop++) {
    const response=await fetch(url,requestInit);
    if([301,302,303,307,308].includes(response.status)) {
      const location=response.headers.get('location'); await response.body?.cancel();
      if(!location) throw new ProviderError('Медіасервіс повернув некоректне перенаправлення.');
      url=networkURL(new URL(location,url));
      if(response.status===303 || ([301,302].includes(response.status) && requestInit.method==='POST')) requestInit={...requestInit,method:'GET',body:undefined};
      continue;
    }
    if(!response.ok) { await response.body?.cancel(); throw new ProviderError(`Медіасервіс повернув HTTP ${response.status}.`); }
    return response;
  }
  throw new ProviderError('Забагато перенаправлень медіасервісу.');
}
async function boundedBody(response,max=12*1024*1024) {
  const chunks=[];let size=0;
  for await(const chunk of response.body) { size+=chunk.length; if(size>max) throw new ProviderError('Відповідь медіасервісу завелика.');chunks.push(chunk); }
  return Buffer.concat(chunks);
}
async function getJSON(url,init) { return JSON.parse((await boundedBody(await providerFetch(url,init))).toString('utf8')); }
async function getText(url,init) { return (await boundedBody(await providerFetch(url,init))).toString('utf8'); }

export function canonicalURL(value,profile=false) {
  value=text(value,2000);
  if(value.startsWith('spotify:track:')) value=`https://open.spotify.com/track/${value.slice(14)}`;
  if(value.startsWith('spotify:playlist:')) value=`https://open.spotify.com/playlist/${value.slice(17)}`;
  if(value.startsWith('spotify:album:')) value=`https://open.spotify.com/album/${value.slice(14)}`;
  let url;try { url=new URL(value); } catch { invalid('Вставте посилання YouTube, SoundCloud або Spotify.'); }
  if(!['https:','http:'].includes(url.protocol) || url.username || url.password || (url.port && !['80','443'].includes(url.port)) || /%|\\/.test(url.pathname)) invalid('Некоректне посилання медіасервісу.');
  const host=url.hostname.toLowerCase();const parts=url.pathname.split('/').filter(Boolean);
  if(['youtube.com','www.youtube.com','m.youtube.com','music.youtube.com','youtu.be','www.youtu.be'].includes(host)) {
    let id=host.endsWith('youtu.be') ? parts[0] : parts[0]==='watch' ? url.searchParams.get('v') : ['shorts','embed','live'].includes(parts[0]) ? parts[1] : null;
    if(id && /^[\w-]{11}$/.test(id)) return {source:'youtube',id,url:`https://www.youtube.com/watch?v=${id}`,kind:'track'};
    if(profile && parts[0]==='playlist' && /^[\w-]{10,200}$/.test(url.searchParams.get('list')||'')) return {source:'youtube',id:url.searchParams.get('list'),url:`https://www.youtube.com/playlist?list=${url.searchParams.get('list')}`,kind:'playlist'};
    if(profile && ((parts[0]?.startsWith('@') && /^[\w@.-]+$/.test(parts[0])) || (['channel','c','user'].includes(parts[0]) && /^[\w.-]+$/.test(parts[1]||'')))) return {source:'youtube',url:`https://www.youtube.com/${parts[0]}${parts[1] && !parts[0].startsWith('@') ? '/'+parts[1] : ''}`,kind:'profile'};
    invalid('Потрібне посилання на відео, публічний канал або плейлист YouTube.');
  }
  if(['soundcloud.com','www.soundcloud.com','m.soundcloud.com'].includes(host)) {
    const collections=['likes','tracks','albums','reposts','popular-tracks','following','followers'];
    if(!parts.length || parts.some(p=>!/[A-Za-z0-9_-]/.test(p)||!/^[A-Za-z0-9_-]+$/.test(p)) || parts.length>3) invalid('Некоректне посилання SoundCloud.');
    if(parts.length===1 && profile) return {source:'soundcloud',url:`https://soundcloud.com/${parts[0]}`,kind:'profile'};
    if(parts.length===3 && parts[1]==='sets') return {source:'soundcloud',url:`https://soundcloud.com/${parts[0]}/sets/${parts[2]}`,kind:'playlist'};
    if(parts.length<2 || collections.includes(parts[1]) || (parts.length===3 && !/^s-[\w-]+$/.test(parts[2]))) invalid('Потрібне посилання на пісню або публічний профіль SoundCloud.');
    const canonical=new URL(`https://soundcloud.com/${parts.join('/')}`);
    const secret=url.searchParams.get('secret_token');if(secret && /^s-[\w-]+$/.test(secret))canonical.searchParams.set('secret_token',secret);
    return {source:'soundcloud',url:String(canonical),kind:'track'};
  }
  if(host==='open.spotify.com') {
    if(parts[0]?.startsWith('intl-'))parts.shift();if(parts[0]==='embed')parts.shift();
    if(['playlist','album'].includes(parts[0]) && /^[A-Za-z0-9]{22}$/.test(parts[1]||'')) return {source:'spotify',id:parts[1],url:`https://open.spotify.com/${parts[0]}/${parts[1]}`,kind:parts[0]};
    if(parts[0]!=='track' || !/^[A-Za-z0-9]{22}$/.test(parts[1]||''))invalid('Для Spotify потрібне посилання на пісню, плейлист або альбом.');
    return {source:'spotify',id:parts[1],url:`https://open.spotify.com/track/${parts[1]}`,kind:'track'};
  }
  invalid('Підтримуються тільки YouTube, SoundCloud та Spotify.');
}
function durationText(duration) { const d=Math.max(0,Math.round(duration));return `${Math.floor(d/60)}:${String(d%60).padStart(2,'0')}`; }
function trackBase(source,id,title,artist,duration,thumbnail,url) {
  duration=Math.max(0,number(duration));
  return {id:`${source==='youtube'?'yt':source==='soundcloud'?'sc':'sp'}_${id}`,title:text(title)||'Без назви',artist:text(artist)||source,duration,duration_formatted:durationText(duration),thumbnail:thumbnail||'',url,source,source_url:url,downloadable:source!=='spotify',is_live:false,preview_start:Math.max(0,Math.min(duration*.4,duration-30)),preview_duration:Math.min(30,duration||30)};
}
function ytTrack(video,artistFallback='YouTube') {
  const id=video.id||video.video_id||video.content_id;
  if(!/^[\w-]{11}$/.test(id||''))return null;
  const badge=video.content_image?.overlays?.flatMap(v=>v.badges||[]).find(b=>/^(\d+:)+\d+$/.test(b.text||''))?.text;
  const badgeDuration=badge?.split(':').reduce((value,part)=>value*60+Number(part),0);
  return {...trackBase('youtube',id,video.title?.toString?.()||video.metadata?.title?.toString?.()||video.title,video.author?.name||video.channel?.name||video.author||(typeof artistFallback==='string'?artistFallback:'YouTube'),video.duration?.seconds||video.duration||badgeDuration,video.thumbnails?.at(-1)?.url||video.content_image?.image?.at(0)?.url||`https://i.ytimg.com/vi/${id}/hqdefault.jpg`,`https://www.youtube.com/watch?v=${id}`),artist_id:video.author?.id||video.channel?.id||'',artist_url:video.author?.url||video.channel?.url||'',artist_avatar:video.author?.thumbnails?.at(-1)?.url||''};
}
function patchMp4Duration(buf, durationSec) {
  if (!Buffer.isBuffer(buf) || !durationSec || durationSec <= 0) return;
  let offset = 0;
  while (offset + 8 <= buf.length) {
    const size = buf.readUInt32BE(offset);
    const type = buf.slice(offset + 4, offset + 8).toString('ascii');
    const actualSize = size === 1 ? Number(buf.readBigUInt64BE(offset + 8)) : size;
    if (actualSize <= 0 || offset + actualSize > buf.length) break;
    if (type === 'moov') {
      patchMoov(buf, offset + (size === 1 ? 16 : 8), offset + actualSize, durationSec);
      break;
    }
    offset += actualSize;
  }
}
function patchMoov(buf, offset, end, durationSec) {
  let movieTimescale = 1000;
  while (offset + 8 <= end) {
    const size = buf.readUInt32BE(offset);
    const type = buf.slice(offset + 4, offset + 8).toString('ascii');
    const actualSize = size === 1 ? Number(buf.readBigUInt64BE(offset + 8)) : size;
    if (actualSize <= 0) break;
    const bodyOffset = offset + (size === 1 ? 16 : 8);
    if (type === 'mvhd' && bodyOffset + 20 <= end) {
      const version = buf.readUInt8(bodyOffset);
      if (version === 0) {
        movieTimescale = buf.readUInt32BE(bodyOffset + 12) || 1000;
        const dur = Math.min(0xffffffff, Math.round(durationSec * movieTimescale));
        buf.writeUInt32BE(dur, bodyOffset + 16);
      } else if (version === 1 && bodyOffset + 32 <= end) {
        movieTimescale = buf.readUInt32BE(bodyOffset + 20) || 1000;
        const dur = BigInt(Math.round(durationSec * movieTimescale));
        buf.writeBigUInt64BE(dur, bodyOffset + 24);
      }
    } else if (type === 'trak') {
      patchTrak(buf, bodyOffset, offset + actualSize, durationSec, movieTimescale);
    }
    offset += actualSize;
  }
}
function patchTrak(buf, offset, end, durationSec, movieTimescale) {
  while (offset + 8 <= end) {
    const size = buf.readUInt32BE(offset);
    const type = buf.slice(offset + 4, offset + 8).toString('ascii');
    const actualSize = size === 1 ? Number(buf.readBigUInt64BE(offset + 8)) : size;
    if (actualSize <= 0) break;
    const bodyOffset = offset + (size === 1 ? 16 : 8);
    if (type === 'tkhd' && bodyOffset + 24 <= end) {
      const version = buf.readUInt8(bodyOffset);
      if (version === 0) {
        const dur = Math.min(0xffffffff, Math.round(durationSec * movieTimescale));
        buf.writeUInt32BE(dur, bodyOffset + 20);
      } else if (version === 1 && bodyOffset + 32 <= end) {
        const dur = BigInt(Math.round(durationSec * movieTimescale));
        buf.writeBigUInt64BE(dur, bodyOffset + 24);
      }
    } else if (type === 'mdia') {
      patchMdia(buf, bodyOffset, offset + actualSize, durationSec);
    }
    offset += actualSize;
  }
}
function patchMdia(buf, offset, end, durationSec) {
  while (offset + 8 <= end) {
    const size = buf.readUInt32BE(offset);
    const type = buf.slice(offset + 4, offset + 8).toString('ascii');
    const actualSize = size === 1 ? Number(buf.readBigUInt64BE(offset + 8)) : size;
    if (actualSize <= 0) break;
    const bodyOffset = offset + (size === 1 ? 16 : 8);
    if (type === 'mdhd' && bodyOffset + 20 <= end) {
      const version = buf.readUInt8(bodyOffset);
      if (version === 0) {
        const timescale = buf.readUInt32BE(bodyOffset + 12) || 44100;
        const dur = Math.min(0xffffffff, Math.round(durationSec * timescale));
        buf.writeUInt32BE(dur, bodyOffset + 16);
      } else if (version === 1 && bodyOffset + 28 <= end) {
        const timescale = buf.readUInt32BE(bodyOffset + 20) || 44100;
        const dur = BigInt(Math.round(durationSec * timescale));
        buf.writeBigUInt64BE(dur, bodyOffset + 24);
      }
    }
    offset += actualSize;
  }
}

function scTrack(track) {
  if(!track?.id || !track.permalink_url)return null;
  let dur = number(track.duration);
  if(dur > 10000) dur = dur / 1000;
  if(!dur || dur <= 0) {
    for (const t of track.media?.transcodings || []) {
      const td = number(t.duration);
      if (td > 0) { dur = td > 10000 ? td / 1000 : td; break; }
    }
  }
  const result=trackBase('soundcloud',track.id,track.title,track.user?.username,dur,(track.artwork_url||track.user?.avatar_url||'').replace('-large.','-t500x500.'),canonicalURL(track.permalink_url).url);
  result.artist_id=String(track.user?.id||'');result.artist_url=track.user?.permalink_url||'';result.artist_avatar=(track.user?.avatar_url||'').replace('-large.','-t500x500.');
  result.downloadable=track.policy==='ALLOW' && track.media?.transcodings?.length>0;result.genre=text(track.genre,100);return result;
}

function detectLanguage(texts) {
  const allText = texts.join(' ').toLowerCase();
  const ukLetters = (allText.match(/[іїєґ]/g) || []).length;
  const ruLetters = (allText.match(/[ыэъё]/g) || []).length;
  const cyrillic = (allText.match(/[\u0400-\u04ff]/g) || []).length;
  const latin = (allText.match(/[a-z]/g) || []).length;

  const ukWords = (allText.match(/\b(не|ти|я|ми|що|як|все|мене|тобі|біль|ніч|очі|серце|дощ|сумно|життя|пісня|любов|кохання|депресія|музика)\b/g) || []).length;
  const ruWords = (allText.match(/\b(не|ты|я|мы|что|как|всё|меня|тебе|боль|ночь|глаза|сердце|дождь|грустно|жизнь|песня|любовь|тоска|грусть|депрессия|музыка)\b/g) || []).length;

  const ukScore = ukLetters * 4 + ukWords * 3;
  const ruScore = ruLetters * 4 + ruWords * 3;

  if (ukScore > ruScore && ukScore > 0) return 'uk';
  if (ruScore > ukScore && ruScore > 0) return 'ru';
  if (cyrillic > latin) {
    return ruWords >= ukWords ? 'ru' : 'uk';
  }
  return 'en';
}

function detectTheme(texts) {
  const allText = texts.join(' ').toLowerCase();
  const scores = {
    depressive: (allText.match(/депресс|депрес|грустн|сумн|тоск|боль|біль|печал|слез|слёз|плач|sad|cry|alone|dark|heartbreak|melanchol|пост-панк|post-punk|думер|doomer|дождь|дощ|одиноч|безысходн/g) || []).length * 2,
    phonk: (allText.match(/phonk|фонк|drift|дрифт|bass|kordhell|playaphonk|aggressive|memphis|speed up/g) || []).length * 2,
    rock: (allText.match(/rock|рок|metal|метал|alternative|альтернатив|punk|панк|grunge|грандж|guitar|гитар/g) || []).length * 2,
    rap: (allText.match(/рэп|реп|rap|trap|треп|трэп|hip hop|хип хоп|drill|дрілл|beat|бит/g) || []).length * 2,
    chill: (allText.match(/lofi|lo-fi|chill|чилл|relax|релакс|ambient|спокой|тиха|sleep|night/g) || []).length * 2,
    pop: (allText.match(/pop|поп|dance|танц|club|клуб|edm|house|хаус|electro|party/g) || []).length * 2,
  };
  let best = 'general';
  let max = 0;
  for (const [k, v] of Object.entries(scores)) {
    if (v > max) { max = v; best = k; }
  }
  return best;
}

function cleanSongTitle(title = '') {
  return String(title)
    .replace(/\(.*?\)|\[.*?\]/g, ' ')
    .replace(/\b(official\s+video|official\s+audio|audio|music\s+video|lyrics?|клип|премьера|трек|remix|ремикс|slowed|reverb|speed\s+up|cover|кавер)\b/gi, ' ')
    .replace(/[-_–—|/\\+:]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function matchesLanguage(track, lang) {
  if (!track || !track.title) return false;
  const text = `${track.title} ${track.artist || ''}`.toLowerCase();
  const cyrillic = (text.match(/[\u0400-\u04ff]/g) || []).length;
  const ukSpecific = /[іїєґ]/i.test(text);
  const ruSpecific = /[ыэъё]/i.test(text);

  if (lang === 'uk') {
    if (ruSpecific) return false;
    return ukSpecific || cyrillic >= 2;
  }
  if (lang === 'ru') {
    if (ukSpecific) return false;
    return ruSpecific || cyrillic >= 2;
  }
  if (lang === 'en') {
    return cyrillic === 0;
  }
  return true;
}

export class MediaProvider {
  constructor(downloadDir,playbackDir=path.join(path.dirname(path.resolve(downloadDir)),'provider-audio'),dataDir=path.dirname(path.resolve(playbackDir))) {
    this.dataDir=path.resolve(dataDir);
    this.downloads=new DownloadQueue(this,path.resolve(downloadDir));
    this.audioCache=new AudioCache(this,path.resolve(playbackDir));
    this.scClient=null;this.scRaw=new Map();this.streams=new Map();
  }
  async youtube() {
    if(!this.ytPromise)this.ytPromise=Innertube.create({lang:'en',location:'US',fetch:providerFetch}).catch(e=>{this.ytPromise=null;throw e;});
    return this.ytPromise;
  }
  async soundcloudClient(refresh=false) {
    if(refresh)this.scClient=null;
    if(!this.scClient)this.scClient=(async()=>{
      const cacheFile=path.join(this.dataDir,'sc-client.json');
      if(!refresh) {
        try {
          const saved=JSON.parse(await fs.readFile(cacheFile,'utf8'));
          if(saved?.id && /^[A-Za-z0-9]{32}$/.test(saved.id) && Date.now()-number(saved.time)<24*60*60*1000) return saved.id;
        } catch {}
      }
      const html=await getText('https://soundcloud.com/',{headers:SC_HEADERS});
      const scripts=[...html.matchAll(/https:\/\/a-v2\.sndcdn\.com\/[^"\s]+\.js/g)].map(m=>m[0]).slice(-16).reverse();
      for(const script of scripts) {
        const js=await getText(script,{headers:SC_HEADERS});
        const id=js.match(/client_id:"([A-Za-z0-9]{32})"/)?.[1];
        if(id) {
          fs.mkdir(this.dataDir,{recursive:true}).then(()=>fs.writeFile(cacheFile,JSON.stringify({id,time:Date.now()}))).catch(()=>{});
          return id;
        }
      }
      throw new ProviderError('SoundCloud змінив публічний API. Спробуйте пізніше.');
    })().catch(e=>{this.scClient=null;throw e;});
    return this.scClient;
  }
  async scAPI(endpoint,params={},signal) {
    const request=async(refresh)=>{
      const url=new URL(`https://api-v2.soundcloud.com/${endpoint.replace(/^\//,'')}`);
      for(const [key,value] of Object.entries({...params,client_id:await this.soundcloudClient(refresh)}))url.searchParams.set(key,String(value));
      return getJSON(url,{headers:SC_HEADERS,signal});
    };
    try { return await request(false); }
    catch(e) {
      if(/HTTP (401|403)\b/.test(e?.message||'') && !signal?.aborted) return request(true);
      throw e;
    }
  }
  rememberSC(raw) { if(raw?.id) { if(this.scRaw.size>=256)this.scRaw.delete(this.scRaw.keys().next().value);this.scRaw.set(raw.permalink_url,raw); }return scTrack(raw); }
  async homeFeed(seeds=[],refresh=false) {
    const artists=[...new Set(seeds.map(t=>text(t.artist,100)).filter(Boolean))].slice(0,12);
    const key=JSON.stringify(artists);
    if(!refresh && this.homeCache?.key===key && Date.now()-this.homeCache.time<1800000)return this.homeCache.feed;
    const previous=this.homeCache?.feed;
    this.homeRound=(this.homeRound ?? Math.floor(Date.now()/86400000))+(refresh ? 1 : 0);
    const queries=feedQueries(artists.map(artist=>({artist})),this.homeRound);
    const feed={loaded:false,personalized:artists.length>0,seed_artist:artists[0]||'',youtube:[],soundcloud:[],recommendations:[],errors:[]};
    this.homeCache={key,time:Date.now(),feed};
    const tasks=[
      this.search(queries.youtube,'youtube',20),
      this.search(queries.soundcloud,'soundcloud',20),
      this.search(queries.discovery,'all',20)
    ];
    const names=['youtube','soundcloud','recommendations'];
    let settled=0;
    tasks.forEach((task,i)=>Promise.resolve(task).then(value=>{feed[names[i]]=diverseTracks(value,previous?.[names[i]]||[]).slice(0,12);},()=>{feed.errors.push(names[i]);}).finally(()=>{settled++;feed.loaded=settled===tasks.length;}));
    return feed;
  }
  async profileAssets(input={}) {
    const tracks=(input.artists||[]).slice(0,16);
    const connections=input.connections||{};
    const key=JSON.stringify([tracks.map(t=>`${t.source}:${t.artist}`).sort(),connections]);
    if(this.profileAssetCache?.key===key)return this.profileAssetCache.data;
    const data={loaded:false,artists:[],connections:{}};
    this.profileAssetCache={key,data};
    const jobs=tracks.map(track=>async()=>{
      const key=`${track.source}:${track.artist}`;
      let name=text(track.artist,200),avatar=track.artist_avatar||'',url=track.artist_url||'';
      if(!avatar && track.source==='soundcloud') {
        const ref=canonicalURL(track.url||track.source_url);
        const raw=this.scRaw.get(ref.url)||await this.scAPI('resolve',{url:ref.url});
        avatar=(raw.user?.avatar_url||'').replace('-large.','-t500x500.');url=raw.user?.permalink_url||url;
      } else if(!avatar && track.source==='youtube') {
        const ref=canonicalURL(track.url||track.source_url);
        const yt=await this.youtube(),info=await yt.getBasicInfo(ref.id,{client:'IOS'});
        if(info.basic_info.channel_id) {
          const channel=await yt.getChannel(info.basic_info.channel_id);
          avatar=channel.metadata?.avatar?.at(-1)?.url||channel.metadata?.thumbnail?.at(-1)?.url||'';
          url=channel.metadata?.url||`https://www.youtube.com/channel/${info.basic_info.channel_id}`;
        }
      }
      data.artists.push({key,name,avatar,url,source:track.source});
    });
    for(const [source,value] of Object.entries(connections)) {
      const url=typeof value==='string'?value:value?.identifier;
      if(!url || source!=='soundcloud')continue;
      jobs.unshift(async()=>{
        const ref=canonicalURL(url,true);if(ref.kind!=='profile')return;
        const user=await this.scAPI('resolve',{url:ref.url});
        if(user.kind==='user')data.connections[source]={name:user.username,avatar:(user.avatar_url||'').replace('-large.','-t500x500.'),description:text(user.description,5000),url:user.permalink_url,followers:user.followers_count,location:[user.city,user.country_code].filter(Boolean).join(', ')};
      });
    }
    (async()=>{for(let i=0;i<jobs.length;i+=3)await Promise.allSettled(jobs.slice(i,i+3).map(job=>job()));data.loaded=true;})().catch(()=>{data.loaded=true;});
    return data;
  }
  async creatorProfile(track) {
    if(!track || typeof track!=='object')invalid('Некоректний автор.');
    const ref=canonicalURL(track.url||track.source_url);
    const key=`${track.source}:${track.id}`;
    if(ref.source==='soundcloud') {
      const raw=this.scRaw.get(ref.url)||await this.scAPI('resolve',{url:ref.url});
      if(!raw.user?.id)throw new ProviderError('SoundCloud не повернув профіль автора.');
      const user=await this.scAPI(`users/${raw.user.id}`);
      const uploads=await this.scAPI(`users/${user.id}/tracks`,{limit:30});
      return {track_key:key,source:'soundcloud',id:String(user.id),name:user.username,avatar:(user.avatar_url||'').replace('-large.','-t500x500.'),banner:user.visuals?.visuals?.[0]?.visual_url||'',description:text(user.description,5000),location:[user.city,user.country_code].filter(Boolean).join(', '),followers:user.followers_count,url:user.permalink_url,tracks:(uploads.collection||[]).map(t=>this.rememberSC(t)).filter(Boolean)};
    }
    if(ref.source==='youtube') {
      const yt=await this.youtube();
      const info=await yt.getBasicInfo(ref.id,{client:'IOS'});
      const id=info.basic_info?.channel_id||track.artist_id;
      if(!id)throw new ProviderError('YouTube не повернув канал автора.');
      const channel=await yt.getChannel(id);
      const metadata=channel.metadata||{};
      let videos=[];
      try { videos=[...(await channel.getVideos()).videos].map(v=>ytTrack(v,metadata.title)).filter(Boolean); } catch {}
      return {track_key:key,source:'youtube',id,name:metadata.title||info.basic_info.author,avatar:metadata.avatar?.at(-1)?.url||metadata.thumbnail?.at(-1)?.url||'',description:text(metadata.description,5000),url:metadata.url||metadata.vanity_channel_url||`https://www.youtube.com/channel/${id}`,tracks:videos};
    }
    throw new ProviderError('Для профілю цього автора потрібне підключення Spotify. Відкрий відповідний трек на YouTube або SoundCloud.');
  }
  async search(query,source='all',count=16) {
    query=text(query,300);count=limit(count);if(!query)return [];
    if(/^https?:\/\/|^spotify:/.test(query))return [await this.resolve(query)];
    source=text(source,30).toLowerCase();if(!['all','youtube','yt','soundcloud','spotify'].includes(source))invalid('Непідтримуваний медіасервіс.');
    if(source==='spotify')throw new ProviderError('Пошук Spotify потребує API-акаунта. Вставте посилання на пісню.','authentication_required');
    const tasks=[];
    if(source==='all'||['youtube','yt'].includes(source))tasks.push((async()=>{const yt=await this.youtube();const found=await yt.search(query,{type:'video'});return [...found.videos].map(ytTrack).filter(Boolean).slice(0,count);})());
    if(source==='all'||source==='soundcloud')tasks.push((async()=>{const found=await this.scAPI('search/tracks',{q:query,limit:count});return (found.collection||[]).map(v=>this.rememberSC(v)).filter(Boolean).slice(0,count);})());
    const results=await Promise.allSettled(tasks);const good=results.filter(r=>r.status==='fulfilled');
    if(!good.length)throw results[0].reason;
    const output=[];const seen=new Set();for(let i=0;i<count;i++)for(const result of good) { const track=result.value[i];if(track && !seen.has(track.id)){output.push(track);seen.add(track.id);} }
    return output.slice(0,count);
  }
  async resolve(value) {
    const ref=canonicalURL(value);
    if(ref.source==='spotify') {
      const metadata=await getJSON(`https://open.spotify.com/oembed?url=${encodeURIComponent(ref.url)}`);
      return {...trackBase('spotify',ref.id,metadata.title,'Spotify',0,metadata.thumbnail_url,ref.url),requires_match:true,downloadable:false,playback_mode:'spotify_embed',embed_url:`https://open.spotify.com/embed/track/${ref.id}`,metadata_provider:'spotify_oembed',notice:'Оберіть відповідну пісню на YouTube або SoundCloud для відтворення й завантаження.'};
    }
    if(ref.source==='soundcloud')return this.rememberSC(await this.scAPI('resolve',{url:ref.url}));
    const yt=await this.youtube();const info=await yt.getBasicInfo(ref.id,{client:'IOS'});const basic=info.basic_info;
    if(!basic?.title)throw new ProviderError('Пісня YouTube недоступна.');
    return {...trackBase('youtube',ref.id,basic.title,basic.author,basic.duration,basic.thumbnail?.at(-1)?.url||`https://i.ytimg.com/vi/${ref.id}/hqdefault.jpg`,ref.url),is_live:!!basic.is_live,downloadable:!basic.is_live};
  }
  async youtubeStreamById(videoId,signal) {
    const yt=await this.youtube();let last;
    // Pass 1: race the fastest adaptive audio-only MP4 clients in parallel.
    const tryAdaptive=async(client)=>{
      const info=await yt.getBasicInfo(videoId,{client});signal?.throwIfAborted();
      if(info.playability_status?.status!=='OK' || info.basic_info.is_live)throw new ProviderError('Ця пісня недоступна для аудіовідтворення.');
      const formats=(info.streaming_data?.adaptive_formats||[]).filter(f=>f.has_audio&&!f.has_video&&f.mime_type?.startsWith('audio/mp4')&&(f.url||f.signature_cipher||f.cipher)&&!f.drm_families?.length);
      formats.sort((a,b)=>b.bitrate-a.bitrate);
      if(!formats.length)throw new ProviderError('YouTube не надав прямий аудіопотік.');
      const f=formats[0];const url=await f.decipher(yt.session.player);networkURL(url);
      // Probe beyond the initial prefix to reject PoToken/preview-only adaptive URLs.
      const size=number(f.content_length);
      const offset=size>2048?Math.min(2097152,size-1024):0;
      const probe=await providerFetch(url,{headers:{range:`bytes=${offset}-${offset+15}`},signal});await probe.body?.cancel();
      return {url,ext:'m4a',mime:f.mime_type.split(';')[0],size,hls:false,singleStream:false,source:'youtube'};
    };
    try {
      return await Promise.any(['YTMUSIC','TV_SIMPLY','IOS'].map(tryAdaptive));
    } catch(agg) {
      if(signal?.aborted)throw signal.reason||new Error('Aborted');
      last=agg?.errors?.[0]||agg;
    }
    // Pass 2: fallback to ANDROID/muxed MP4 (itag=18 with AAC audio) for PoToken-gated videos.
    for(const client of ['ANDROID','YTMUSIC','TV_SIMPLY']) {
      try {
        const info=await yt.getBasicInfo(videoId,{client});signal?.throwIfAborted();
        if(info.playability_status?.status!=='OK' || info.basic_info.is_live)continue;
        const muxed=(info.streaming_data?.formats||[]).filter(f=>f.has_audio&&f.mime_type?.startsWith('video/mp4')&&(f.url||f.signature_cipher||f.cipher)&&!f.drm_families?.length);
        if(!muxed.length)continue;
        const f=muxed[0];const url=await f.decipher(yt.session.player);networkURL(url);
        const probe=await providerFetch(url,{headers:{range:'bytes=0-1023'},signal});
        const rangeTotal=Number(probe.headers.get('content-range')?.split('/')[1]||0);
        await probe.body?.cancel();
        return {url,ext:'m4a',mime:'audio/mp4',size:number(f.content_length)||rangeTotal||0,hls:false,singleStream:true,source:'youtube'};
      } catch(e) { last=e;if(signal?.aborted)throw e; }
    }
    throw last||new ProviderError('YouTube не надав аудіопотік.');
  }
  async youtubeFallbackForSoundCloud(raw,track,signal) {
    const artist=text(raw?.user?.username||track?.artist||'',100);
    const title=text(raw?.title||track?.title||'',150);
    const query=`${artist} ${title}`.trim();
    if(!query)return null;
    const expectedSec=Math.max(0,number(raw?.full_duration||raw?.duration)/1000 || number(track?.duration));
    try {
      const candidates=await this.search(`${query} audio`,'youtube',5);
      signal?.throwIfAborted();
      const sorted=[...candidates].filter(c=>c && !c.is_live).sort((a,b)=>{
        if(!expectedSec)return 0;
        const da=a.duration>0?Math.abs(a.duration-expectedSec):9999;
        const db=b.duration>0?Math.abs(b.duration-expectedSec):9999;
        return da-db;
      });
      for(const candidate of sorted.slice(0,2)) {
        try {
          const ytRef=canonicalURL(candidate.url||candidate.source_url);
          if(ytRef.source==='youtube')return await this.youtubeStreamById(ytRef.id,signal);
        } catch(e) { if(signal?.aborted)throw e; }
      }
    } catch(e) { if(signal?.aborted)throw e; }
    return null;
  }
  async stream(track,refresh=false,signal) {
    if(!track || typeof track!=='object')invalid('Некоректна пісня.');
    const ref=canonicalURL(track.url||track.source_url);if(ref.source==='spotify')throw new ProviderError('Спочатку оберіть відповідну пісню YouTube або SoundCloud.','match_required');
    const cached=this.streams.get(ref.url);if(!refresh && cached && cached.expires>Date.now())return cached;
    signal?.throwIfAborted();let media;
    if(ref.source==='youtube') {
      media=await this.youtubeStreamById(ref.id,signal);
    } else {
      const raw=this.scRaw.get(ref.url)||await this.scAPI('resolve',{url:ref.url},signal);
      this.rememberSC(raw);
      // Many popular SoundCloud tracks are Go+ SNIP/MONETIZE (30s preview only) or BLOCK.
      // Automatically resolve the full song via YouTube before falling back to SoundCloud preview.
      if(raw.policy!=='ALLOW') {
        media=await this.youtubeFallbackForSoundCloud(raw,track,signal);
        if(!media && raw.policy==='BLOCK')throw new ProviderError('SoundCloud не дозволяє відтворення цієї пісні.');
      }
      if(!media) {
        const transcodings=(raw.media?.transcodings||[]).filter(t=>{
          const proto=String(t.format?.protocol||'').toLowerCase();
          const preset=String(t.preset||'').toLowerCase();
          const mime=String(t.format?.mime_type||'').toLowerCase();
          if(proto.includes('encrypted') || preset.includes('encrypted'))return false;
          if(proto!=='progressive' && proto!=='hls')return false;
          return ['audio/mpeg','audio/mp4'].some(m=>mime.startsWith(m));
        });
        transcodings.sort((a,b)=>Number(b.format.protocol==='progressive')-Number(a.format.protocol==='progressive') || Number(b.format.mime_type.startsWith('audio/mpeg'))-Number(a.format.mime_type.startsWith('audio/mpeg')));
        let last;
        for(const t of transcodings) {
          try {
            const fetchTranscoding=async(forceRefresh)=>{
              const url=networkURL(t.url);url.searchParams.set('client_id',await this.soundcloudClient(forceRefresh));
              if(raw.track_authorization)url.searchParams.set('track_authorization',raw.track_authorization);
              return getJSON(url,{headers:SC_HEADERS,signal});
            };
            let result;
            try { result=await fetchTranscoding(false); }
            catch(e) { if(/HTTP (401|403)\b/.test(e?.message||'') && !signal?.aborted) result=await fetchTranscoding(true); else throw e; }
            networkURL(result.url);
            media={url:result.url,ext:t.format.mime_type.startsWith('audio/mp4')?'m4a':'mp3',mime:t.format.mime_type.split(';')[0],size:0,hls:t.format.protocol==='hls',singleStream:false,source:'soundcloud'};break;
          }catch(e){last=e;if(signal?.aborted)throw e;}
        }
        // SoundCloud increasingly serves only DRM-encrypted (cbcs/ctr-encrypted-hls) streams for many tracks.
        // Fall back seamlessly to the matching full YouTube audio stream whenever no unencrypted stream exists.
        if(!media) {
          media=await this.youtubeFallbackForSoundCloud(raw,track,signal);
        }
        if(!media)throw last||new ProviderError('SoundCloud не надав незашифрований аудіопотік.');
      }
    }
    signal?.throwIfAborted();media.expires=Date.now()+5*60*1000;
    if(this.streams.size>=128)this.streams.delete(this.streams.keys().next().value);this.streams.set(ref.url,media);return media;
  }
  async playbackSource(track) {
    if(track?.matched_from && track.match_confirmed!==true)throw new ProviderError('Підтвердьте вибрану відповідність Spotify.','match_required');
    const ref=canonicalURL(track?.url||track?.source_url);
    if(ref.source==='spotify')throw new ProviderError('Спочатку оберіть відповідну пісню YouTube або SoundCloud.','match_required');
    // 1. Instant local disk cache hit (~1 ms).
    const cached=await this.audioCache.getCached(ref.url);
    if(cached)return {kind:'file',path:cached};
    // 2. Resolve direct stream metadata.
    const media=await this.stream(track,false);
    const mediaSource=media.source||ref.source;
    // 3. Use Rust ProgressiveReader for streamable formats (YouTube MP4 with faststart moov@28, SoundCloud progressive MP3)
    //    so even 60-minute mixes start playing after the first ~256 KiB (~0.5-1.2s instead of 30s).
    const progressiveEligible=!media.hls && (mediaSource==='youtube' || media.ext==='mp3');
    if(progressiveEligible) {
      return {kind:'stream',url:media.url,size:media.size||0,chunked:mediaSource==='youtube' && !media.singleStream && media.size>0,sc_headers:mediaSource==='soundcloud',cache_key:ref.url};
    }
    // 4. HLS and muxed MP4 fallback use our fast parallel AudioCache downloader.
    const filePath=await this.audioCache.get(track);
    return {kind:'file',path:filePath};
  }
  async importProfile(source,identifier) {
    source=text(source,30).toLowerCase();identifier=text(identifier,2000);
    if(source==='spotify') {
      if(identifier.startsWith('spotify:playlist:'))identifier=`https://open.spotify.com/playlist/${identifier.slice(17)}`;
      if(identifier.startsWith('spotify:album:'))identifier=`https://open.spotify.com/album/${identifier.slice(14)}`;
      if(identifier.startsWith('spotify:track:'))identifier=`https://open.spotify.com/track/${identifier.slice(14)}`;
      const playlistMatch = identifier.match(/(playlist|album)\/([A-Za-z0-9]{22})/);
      if(playlistMatch) {
        const type = playlistMatch[1];
        const id = playlistMatch[2];
        try {
          const html = await getText(`https://open.spotify.com/embed/${type}/${id}`, { headers: { 'user-agent': UA } });
          const m = html.match(/<script id="__NEXT_DATA__"[^>]*>(.*?)<\/script>/s) || html.match(/<script id="initial-state"[^>]*>(.*?)<\/script>/s);
          if(m) {
            const data = JSON.parse(m[1]);
            const entity = data.props?.pageProps?.state?.data?.entity;
            if(entity && Array.isArray(entity.trackList) && entity.trackList.length > 0) {
              const cover = entity.coverArt?.sources?.[0]?.url || '';
              const albumTitle = entity.title || entity.name || 'Spotify';
              return entity.trackList.slice(0, 100).map(t => {
                const trackId = (t.uri || '').replace('spotify:track:', '') || t.uid || randomUUID();
                const duration = Math.max(0, number(t.duration) / 1000);
                const trackUrl = `https://open.spotify.com/track/${trackId}`;
                return {
                  ...trackBase('spotify', trackId, t.title, t.subtitle || albumTitle, duration, cover, trackUrl),
                  requires_match: true,
                  downloadable: false,
                  playback_mode: 'spotify_embed',
                  embed_url: `https://open.spotify.com/embed/track/${trackId}`,
                  metadata_provider: 'spotify_embed',
                  notice: 'Оберіть відповідну пісню на YouTube або SoundCloud для відтворення й завантаження.'
                };
              });
            }
          }
        } catch(e) {
          throw new ProviderError('Не вдалося розібрати плейлист або альбом Spotify: ' + cleanError(e));
        }
      }
      if(/^https?:\/\/open\.spotify\.com\/track\//.test(identifier)) {
        const track = await this.resolve(identifier);
        if(track.source !== 'spotify') invalid('Потрібне посилання Spotify.');
        return [track];
      }
      return (await this.search(identifier, 'all', 20));
    }
    if(source==='soundcloud') {
      if(!identifier.startsWith('http'))identifier=`https://soundcloud.com/${identifier.replace(/^@/,'')}`;
      const ref=canonicalURL(identifier,true);if(ref.source!=='soundcloud')invalid('Потрібне посилання SoundCloud.');
      const profile=await this.scAPI('resolve',{url:ref.url});
      if(profile.kind==='track')return [this.rememberSC(profile)];
      if(profile.kind==='playlist') {
        const tracks = (profile.tracks || []).map(t => this.rememberSC(t)).filter(Boolean);
        if(tracks.length > 0) return tracks.slice(0, 100);
      }
      if(profile.kind==='user'&&profile.id) {
        const tracks = [];
        const seen = new Set();
        const addTracks = (list) => {
          for(const item of (list || [])) {
            const raw = item.track || item;
            if(raw && raw.id && !seen.has(raw.id)) {
              seen.add(raw.id);
              const t = this.rememberSC(raw);
              if(t) tracks.push(t);
            }
          }
        };
        try {
          const likes = await this.scAPI(`users/${profile.id}/likes`, { limit: 50 });
          addTracks(likes.collection);
        } catch {}
        try {
          const playlists = await this.scAPI(`users/${profile.id}/playlists`, { limit: 5 });
          for(const p of (playlists.collection || [])) addTracks(p.tracks);
        } catch {}
        try {
          const userTracks = await this.scAPI(`users/${profile.id}/tracks`, { limit: 50 });
          addTracks(userTracks.collection);
        } catch {}
        if(tracks.length > 0) return tracks.slice(0, 100);
        throw new ProviderError('У профілі SoundCloud не знайдено пісень чи вподобань.');
      }
      throw new ProviderError('Публічний профіль або плейлист SoundCloud не знайдено.');
    }
    if(['youtube','yt'].includes(source)) {
      if(identifier.startsWith('@'))identifier=`https://www.youtube.com/${identifier}`;
      if(!identifier.startsWith('http')) {
        const yt = await this.youtube();
        const found = await yt.search(identifier, { type: 'video' });
        return [...found.videos].map(ytTrack).filter(Boolean).slice(0, 40);
      }
      const ref=canonicalURL(identifier,true);if(ref.source!=='youtube')invalid('Потрібне посилання YouTube.');
      if(ref.kind==='track')return [await this.resolve(ref.url)];
      const yt=await this.youtube();
      if(ref.kind==='playlist'){const playlist=await yt.getPlaylist(ref.id);return [...playlist.videos].map(ytTrack).filter(Boolean).slice(0,60);}
      const endpoint=await yt.resolveURL(ref.url);const id=endpoint.payload?.browseId;
      if(!id)throw new ProviderError('Публічний канал YouTube не знайдено.');
      const channel=await yt.getChannel(id);const videos=await channel.getVideos();return [...videos.videos].map(video=>ytTrack(video,channel.metadata?.title)).filter(Boolean).slice(0,60);
    }
    invalid('Непідтримувана платформа.');
  }
  async detectConnectedAccounts(email='', name='') {
    email = text(email, 254);
    name = text(name, 100);
    const cleanEmail = email.trim().toLowerCase();
    const username = (cleanEmail.split('@')[0] || name || 'user').toLowerCase().replace(/[^a-z0-9._-]/g, '');
    const cleanHandle = username.replace(/[^a-z0-9_-]/g, '');

    const result = {
      youtube: {
        found: !!cleanEmail,
        name: name || username || 'YouTube Music',
        identifier: cleanHandle ? `@${cleanHandle}` : ''
      },
      soundcloud: { found: false, name: '', identifier: '' },
      spotify: { found: false, name: '', identifier: '' }
    };

    // 1. YouTube / YouTube Music channel check
    if (cleanHandle) {
      try {
        const yt = await this.youtube();
        const endpoint = await yt.resolveURL(`https://www.youtube.com/@${cleanHandle}`);
        if (endpoint?.payload?.browseId) {
          const channel = await yt.getChannel(endpoint.payload.browseId);
          const channelTitle = channel.metadata?.title || name || `@${cleanHandle}`;
          result.youtube = {
            found: true,
            name: channelTitle,
            identifier: `@${cleanHandle}`
          };
        }
      } catch {}
    }

    // 2. SoundCloud user check
    if (username) {
      try {
        const sc = await this.scAPI('resolve', { url: `https://soundcloud.com/${username}` });
        if (sc && sc.kind === 'user' && sc.username) {
          result.soundcloud = {
            found: true,
            name: sc.username,
            identifier: sc.permalink_url || `https://soundcloud.com/${username}`
          };
        }
      } catch {}

      if (!result.soundcloud.found && cleanHandle && cleanHandle !== username) {
        try {
          const sc2 = await this.scAPI('resolve', { url: `https://soundcloud.com/${cleanHandle}` });
          if (sc2 && sc2.kind === 'user' && sc2.username) {
            result.soundcloud = {
              found: true,
              name: sc2.username,
              identifier: sc2.permalink_url || `https://soundcloud.com/${cleanHandle}`
            };
          }
        } catch {}
      }

      if (!result.soundcloud.found) {
        try {
          const scSearch = await this.scAPI('search/users', { q: username, limit: 5 });
          const matches = scSearch?.collection || [];
          for (const u of matches) {
            if (u?.username && (u.permalink?.toLowerCase() === username || u.username.toLowerCase() === username)) {
              result.soundcloud = {
                found: true,
                name: u.username,
                identifier: u.permalink_url || `https://soundcloud.com/${u.permalink}`
              };
              break;
            }
          }
        } catch {}
      }
    }

    // 3. Spotify user / public playlists check
    if (username) {
      try {
        const profileUrl = `https://open.spotify.com/user/${username}`;
        const res = await fetch(profileUrl, {
          headers: { 'user-agent': UA },
          signal: AbortSignal.timeout(5000)
        });
        if (res.ok) {
          const html = await res.text();
          if (!html.includes('Page not found') && !html.includes('Couldn\'t find that user')) {
            let spName = name || username;
            const match = html.match(/<title>([^<]+)<\/title>/) || html.match(/<meta property="og:title" content="([^"]+)"/);
            if (match && !match[1].toLowerCase().includes('spotify')) {
              spName = match[1].replace(/ \| Spotify$/, '').trim();
            }
            result.spotify = {
              found: true,
              name: spName,
              identifier: profileUrl
            };
          }
        }
      } catch {}

      if (!result.spotify.found) {
        try {
          const searchUrl = `https://open.spotify.com/search/${encodeURIComponent(username)}`;
          const searchRes = await fetch(searchUrl, {
            headers: { 'user-agent': UA },
            signal: AbortSignal.timeout(5000)
          });
          if (searchRes.ok) {
            const html = await searchRes.text();
            const playlistMatch = html.match(/href="\/playlist\/([A-Za-z0-9]{22})"/);
            if (playlistMatch) {
              result.spotify = {
                found: true,
                name: `${name || username} (Spotify)`,
                identifier: `https://open.spotify.com/playlist/${playlistMatch[1]}`
              };
            }
          }
        } catch {}
      }
    }

    return result;
  }
  async getInfiniteRecommendations(context = {}, count = 16) {
    if (!context || typeof context !== 'object') invalid('Некоректний контекст рекомендацій.');
    count = limit(count, 10, 30);
    const tracks = Array.isArray(context.tracks) ? context.tracks : [];
    const history = Array.isArray(context.history) ? context.history : [];
    const excludeIds = new Set([
      ...(Array.isArray(context.exclude_ids) ? context.exclude_ids : []),
      ...tracks.map(t => t?.id),
      ...history.map(t => t?.id)
    ].filter(Boolean));
    const excludedTitles = new Set([
      ...(Array.isArray(context.exclude_titles) ? context.exclude_titles : [])
        .map(v => cleanSongTitle(v).toLowerCase()),
      ...tracks.map(t => cleanSongTitle(t?.title || '').toLowerCase()),
      ...history.map(t => cleanSongTitle(t?.title || '').toLowerCase())
    ].filter(t => t.length >= 3));
    const seed = Number(context.seed) || 0;

    // 1. Gather text corpus and determine language & theme
    const sampleTexts = [
      text(context.playlist_name, 100),
      ...tracks.slice(0, 30).map(t => `${text(t.title, 100)} ${text(t.artist, 80)} ${text(t.genre, 60)}`)
    ].filter(Boolean);

    const lang = context.preferred_language || detectLanguage(sampleTexts);
    const theme = context.preferred_theme || detectTheme(sampleTexts);

    // 2. Identify distinct artists from queue + history
    const artists = [...new Set([...tracks, ...history].map(t => text(t?.artist, 100)).filter(a => a && a !== 'YouTube' && a !== 'SoundCloud' && a !== 'Spotify'))];

    // 3. Gather fresh candidates from SoundCloud Related API + varied artist/genre discovery
    const rawCandidates = [];

    // Rotate seed tracks across queue/history so consecutive rounds don't pull the exact same related pool.
    const seedPool = [
      ...(context.current_track ? [context.current_track] : []),
      ...tracks.slice(-8).reverse(),
      ...history.slice(0, 8)
    ].filter(Boolean);
    const seedTrack = seedPool.length > 0 ? seedPool[seed % seedPool.length] : null;
    const altSeedTrack = seedPool.length > 1 ? seedPool[(seed + 2) % seedPool.length] : null;

    const collectScRelated = async (baseTrack) => {
      if (!baseTrack) return;
      let scId = null;
      if (typeof baseTrack.id === 'string' && baseTrack.id.startsWith('sc_')) {
        scId = baseTrack.id.replace(/^sc_/, '');
      } else if (baseTrack.url && baseTrack.url.includes('soundcloud.com')) {
        try {
          const ref = canonicalURL(baseTrack.url);
          if (ref.source === 'soundcloud') scId = ref.id;
        } catch {}
      }
      if (!scId && baseTrack.title) {
        try {
          const found = await this.scAPI('search/tracks', { q: `${baseTrack.title} ${baseTrack.artist || ''}`, limit: 1 });
          scId = found?.collection?.[0]?.id;
        } catch {}
      }
      if (scId) {
        try {
          const relatedRes = await this.scAPI(`tracks/${scId}/related`, { limit: 25 });
          const relatedTracks = (relatedRes?.collection || []).map(t => this.rememberSC(t)).filter(Boolean);
          rawCandidates.push(...relatedTracks);
        } catch {}
      }
    };

    await collectScRelated(seedTrack);
    if (altSeedTrack && altSeedTrack.id !== seedTrack?.id) {
      await collectScRelated(altSeedTrack);
    }

    // 4. Fresh tracks from rotating artists and theme discovery (never re-searching already-heard song titles!)
    if (artists.length > 0) {
      const artist = artists[seed % artists.length];
      try {
        const artistRes = await this.scAPI('search/tracks', { q: artist, limit: 12, offset: (seed % 3) * 8 });
        const artistTracks = (artistRes?.collection || []).map(t => this.rememberSC(t)).filter(Boolean);
        rawCandidates.push(...artistTracks);
      } catch {}
    }

    // 5. YouTube fresh discovery fallback/supplement
    if (rawCandidates.length < count * 2) {
      try {
        const themeQueries = {
          depressive: ['sad indie post punk', 'dark melancholic music', 'doomer playlist songs'],
          phonk: ['drift phonk tracks', 'brazilian phonk bass', 'aggressive phonk'],
          rock: ['alternative rock hits', 'indie rock songs', 'modern rock tracks'],
          rap: ['underground rap tracks', 'hip hop beats vocal', 'new rap songs'],
          chill: ['chill indie vibes', 'night drive music', 'ambient electronic'],
          pop: ['indie pop tracks', 'synth pop songs', 'electronic pop'],
          general: ['indie music tracks', 'new music discovery', 'electronic vocal']
        };
        const pool = themeQueries[theme] || themeQueries.general;
        const pickedArtist = artists.length > 0 ? artists[(seed + 1) % artists.length] : '';
        const ytQuery = pickedArtist ? `${pickedArtist} mix` : pool[seed % pool.length];
        const ytTracks = await this.search(ytQuery, 'youtube', 14);
        rawCandidates.push(...ytTracks);
      } catch {}
    }

    // 6. Strict deduplication by ID, normalized title, and artist cap
    const candidates = [];
    const seenCandidateIds = new Set(excludeIds);
    const seenTitles = new Set(excludedTitles);
    const artistCounts = new Map();

    const matchesExistingTitle = (cleaned) => {
      if (!cleaned) return true;
      if (seenTitles.has(cleaned)) return true;
      if (cleaned.length >= 6) {
        for (const existing of seenTitles) {
          if (existing.length >= 6 && (cleaned.includes(existing) || existing.includes(cleaned))) {
            return true;
          }
        }
      }
      return false;
    };

    // Light deterministic shuffle of rawCandidates based on seed so order varies every round.
    const ordered = [...rawCandidates];
    for (let i = ordered.length - 1; i > 0; i--) {
      const j = Math.abs((seed * 2654435761 + i * 2246822519) | 0) % (i + 1);
      [ordered[i], ordered[j]] = [ordered[j], ordered[i]];
    }

    for (const track of ordered) {
      if (!track || !track.id || seenCandidateIds.has(track.id)) continue;

      // Language filter
      if (!matchesLanguage(track, lang)) continue;

      // Duration sanity check: reject < 45s (jingles/previews) or > 660s (11 min mixes)
      if (track.duration > 0 && (track.duration < 45 || track.duration > 660)) continue;

      const cleanedTitle = cleanSongTitle(track.title).toLowerCase();
      if (matchesExistingTitle(cleanedTitle)) continue;

      const artistKey = text(track.artist, 80).toLowerCase();
      if (artistKey && (artistCounts.get(artistKey) || 0) >= 2) continue;

      seenTitles.add(cleanedTitle);
      seenCandidateIds.add(track.id);
      if (artistKey) artistCounts.set(artistKey, (artistCounts.get(artistKey) || 0) + 1);
      candidates.push({
        ...track,
        is_radio_recommendation: true,
        detected_language: lang,
        detected_theme: theme
      });

      if (candidates.length >= count) break;
    }

    return candidates.slice(0, count);
  }
  async dispatch(method,args=[]) {
    const arity={ping:0,search:3,get_home_feed:2,get_creator_profile:1,get_profile_assets:1,get_discover_tracks:1,resolve_direct_url:1,get_stream:2,get_playback_file:1,get_playback_source:1,prefetch_playback_file:1,get_similar_tracks:3,get_infinite_recommendations:2,match_spotify_track:3,import_external_profile:2,download_track:1,get_downloads:0,get_download_job:1,cancel_download:1,detect_connected_accounts:2};
    if(!Object.hasOwn(arity,method))throw new ProviderError(`Unsupported provider method: ${text(method,100)}`,'unsupported_method');
    if(args.length>arity[method])invalid('Забагато аргументів методу.');
    switch(method) {
      case 'ping':return {protocol:1,engine:'youtubei.js',engine_version:'18.1.0',runtime:'node',runtime_version:process.version,runtime_available:true,runtime_bundled:['soundflow-node.exe','soundflow-node'].includes(path.basename(process.execPath).toLowerCase()),worker:'soundflow-media-provider'};
      case 'search':return this.search(args[0],args[1]||'all',args[2]??16);
      case 'get_home_feed':return this.homeFeed(args[0],args[1]===true);
      case 'get_creator_profile':return this.creatorProfile(args[0]);
      case 'get_profile_assets':return this.profileAssets(args[0]);
      case 'get_discover_tracks':return this.search(GENRES[text(args[0],100)||'lofi']||text(args[0],100),'all',20);
      case 'resolve_direct_url':return this.resolve(args[0]);
      case 'get_stream':{ const media=await this.stream(args[0],!!args[1]);if(media.hls)throw new ProviderError('Ця пісня SoundCloud має лише сегментований потік. Завантажте її для відтворення.','hls_download_required');return media.url; }
      case 'get_playback_file':return this.audioCache.get(args[0]);
      case 'get_playback_source':return this.playbackSource(args[0]);
      case 'prefetch_playback_file':this.audioCache.prefetch(args[0]);return true;
      case 'get_similar_tracks': {const track=args[0];if(!track||typeof track!=='object')invalid('Некоректна пісня.');const exclude=new Set([track.id,...(Array.isArray(args[2])?args[2]:[])]);return this.getInfiniteRecommendations({tracks:[track],exclude_ids:[...exclude],seed:0},limit(args[1],10,30));}
      case 'get_infinite_recommendations':return this.getInfiniteRecommendations(args[0],args[1]??16);
      case 'match_spotify_track': {const original=args[0];if(!original||canonicalURL(original.url||original.source_url).source!=='spotify')invalid('Потрібна пісня Spotify.');const found=await this.search(`${original.artist==='Spotify'?'':text(original.artist,150)} ${text(original.title,200)}`,args[1]||'all',limit(args[2],6,12));return found.map(t=>({...t,matched_from:{id:original.id,title:original.title,artist:original.artist,url:original.url,source:'spotify'},match_confirmed:false}));}
      case 'import_external_profile':return this.importProfile(...args);
      case 'detect_connected_accounts':return this.detectConnectedAccounts(args[0],args[1]);
      case 'download_track':return this.downloads.enqueue(args[0]);
      case 'get_downloads':return this.downloads.list();
      case 'get_download_job':return this.downloads.get(args[0]);
      case 'cancel_download':return this.downloads.cancel(args[0]);
    }
  }
  async close() { await Promise.allSettled([this.downloads.close(),this.audioCache.close()]); }
}

export function safeFilename(value) {
  let name=text(value,150).replace(/[<>:"/\\|?*%\x00-\x1f]/g,' ').replace(/\s+/g,' ').replace(/[. ]+$/g,'').slice(0,100)||'SoundFlow';
  if(/^(con|prn|aux|nul|com\d|lpt\d)(\.|$)/i.test(name))name=`_${name}`;return name;
}
const ACTIVE=new Set(['queued','downloading','processing','cancelling']);
export class DownloadQueue {
  constructor(provider,root,{maxBytes=MAX_MEDIA_BYTES,cache=false}={}) { this.provider=provider;this.root=root;this.maxBytes=maxBytes;this.cache=cache;this.jobs=new Map();this.running=new Map();this.tasks=new Set();this.closed=false; }
  public(job) { const {controller,done,resolveDone,...result}=job;return structuredClone(result); }
  list() { return [...this.jobs.values()].reverse().map(j=>this.public(j)); }
  get(id) { const job=this.jobs.get(text(id,100));return job?this.public(job):null; }
  enqueue(track) {
    if(this.closed)throw new ProviderError('Медіарушій завершує роботу.');
    if(!track||typeof track!=='object')invalid('Некоректна пісня.');
    const ref=canonicalURL(track.url||track.source_url);
    if(ref.source==='spotify')throw new ProviderError('Оберіть відповідну пісню YouTube або SoundCloud.','match_required');
    if(track.matched_from && track.match_confirmed!==true)throw new ProviderError('Підтвердьте вибрану відповідність Spotify.','match_required');
    if(track.source && track.source!==ref.source)invalid('Джерело пісні не відповідає посиланню.');
    for(const job of this.jobs.values())if(job.url===ref.url && ACTIVE.has(job.status))return {success:true,job:this.public(job),duplicate:true};
    if([...this.jobs.values()].filter(j=>ACTIVE.has(j.status)).length>=25)throw new ProviderError('Черга завантажень заповнена.');
    const now=Date.now()/1000;const normalized={id:text(track.id,100),title:text(track.title),artist:text(track.artist),thumbnail:text(track.thumbnail,2000),duration:Math.max(0,number(track.duration)),source:ref.source,url:ref.url,...(track.matched_from?{matched_from:structuredClone(track.matched_from)}:{})};
    let resolveDone;const done=new Promise(r=>{resolveDone=r;});
    const job={id:randomUUID(),status:'queued',progress:0,downloaded_bytes:0,total_bytes:0,speed:0,eta:null,created_at:now,updated_at:now,track:normalized,title:normalized.title,source:ref.source,url:ref.url,path:null,file_path:null,filename:null,format:null,error:null,controller:new AbortController(),done,resolveDone};
    this.jobs.set(job.id,job);while(this.jobs.size>50){const old=[...this.jobs.values()].find(j=>!ACTIVE.has(j.status));if(!old)break;this.jobs.delete(old.id);}
    const result={success:true,job:this.public(job)};queueMicrotask(()=>this.pump());return result;
  }
  cancel(id) {
    const job=this.jobs.get(text(id,100));if(!job)return {success:false,error:'Завантаження не знайдено.'};
    if(!ACTIVE.has(job.status))return {success:job.status==='cancelled',job:this.public(job)};
    const wasQueued=job.status==='queued';
    job.status=wasQueued?'cancelled':'cancelling';job.updated_at=Date.now()/1000;job.controller.abort();
    if(wasQueued)job.resolveDone?.();
    return {success:true,job:this.public(job)};
  }
  waitFor(id) { return this.jobs.get(text(id,100))?.done||Promise.resolve(); }
  pump() {
    if(this.closed)return;
    for(const job of this.jobs.values())if(job.status==='queued' && this.running.size<2) {
      const task=this.run(job).finally(()=>{this.running.delete(job.id);this.tasks.delete(task);this.pump();});
      this.running.set(job.id,task);this.tasks.add(task);
    }
  }
  async run(job) {
    const signal=job.controller.signal;let temporary;let finalPath;const started=Date.now();
    const update=()=>{job.updated_at=Date.now()/1000;job.speed=Math.round(job.downloaded_bytes/Math.max(1,(Date.now()-started)/1000));job.eta=job.total_bytes&&job.speed?Math.max(0,(job.total_bytes-job.downloaded_bytes)/job.speed):null;};
    try {
      job.status='downloading';await fs.mkdir(this.root,{recursive:true});
      const root=await fs.realpath(this.root);
      const executeDownload=async(forceRefresh)=>{
        const media=await this.provider.stream(job.track,forceRefresh,signal);signal.throwIfAborted();
        const mediaSource=media.source||job.source;
        const basename=`${this.cache?'sf-audio':safeFilename(`${job.track.artist} - ${job.track.title}`)}-${job.id}.${media.ext}`;
        finalPath=path.join(root,basename);temporary=`${finalPath}.part`;job.format=media.ext;
        job.downloaded_bytes=0;job.total_bytes=media.size||0;
        const file=await fs.open(temporary,'w');
        try {
          const writeBufferAt=async(buf,position)=>{
            let written=0;
            while(written<buf.length){
              const result=position==null?await file.write(buf,written):await file.write(buf,written,buf.length-written,position+written);
              if(!result.bytesWritten)throw new ProviderError('Не вдалося записати аудіофайл.');
              written+=result.bytesWritten;
            }
          };
          const writeResponse=async(url,index,total,range)=>{
            const headers={...(mediaSource==='soundcloud'?SC_HEADERS:{}),...(range?{range:`bytes=${range.start}-${range.end}`}:{})};
            const response=await providerFetch(url,{signal,headers});
            const bytes=number(response.headers.get('content-length'));
            if(total===1)job.total_bytes=bytes||media.size||0;
            if(range && response.status!==206)throw new ProviderError('YouTube не надав запитану частину аудіофайлу.');
            if(bytes>this.maxBytes)throw new ProviderError('Пісня завелика для завантаження.');
            let received=0;
            for await(const chunk of response.body) {
              signal.throwIfAborted();if(job.downloaded_bytes+chunk.length>this.maxBytes)throw new ProviderError('Пісня завелика для завантаження.');
              await writeBufferAt(chunk,range?range.start+received:null);
              job.downloaded_bytes+=chunk.length;received+=chunk.length;
              job.progress=job.total_bytes?Math.min(99,job.downloaded_bytes/job.total_bytes*100):Math.min(99,(index+.5)/total*100);update();
            }
            if(range && received!==range.end-range.start+1)throw new ProviderError('YouTube повернув неповний аудіофрагмент.');
            if(total>1)job.progress=Math.min(99,(index+1)/total*100);
          };
          if(media.hls) {
            let playlistUrl=media.url;
            let playlist=await getText(playlistUrl,{signal,headers:SC_HEADERS});
            if(/#EXT-X-STREAM-INF/.test(playlist)) {
              const variant=playlist.split(/\r?\n/).find(line=>line.trim()&&!line.startsWith('#'));
              if(!variant)throw new ProviderError('Непідтримуваний сегментований потік.');
              playlistUrl=String(networkURL(new URL(variant.trim(),playlistUrl)));
              playlist=await getText(playlistUrl,{signal,headers:SC_HEADERS});
            }
            if(/#EXT-X-KEY:.*METHOD=(?!NONE)/.test(playlist))throw new ProviderError('Зашифровані потоки не підтримуються.');
            const urls=[];const init=playlist.match(/#EXT-X-MAP:URI="([^"]+)"/)?.[1];if(init)urls.push(String(networkURL(new URL(init,playlistUrl))));
            for(const line of playlist.split(/\r?\n/))if(line.trim() && !line.startsWith('#'))urls.push(String(networkURL(new URL(line.trim(),playlistUrl))));
            if(!urls.length||urls.length>4000 || /#EXT-X-STREAM-INF|#EXT-X-BYTERANGE/.test(playlist))throw new ProviderError('Непідтримуваний сегментований потік.');
            // Fetch HLS segments in ordered parallel batches of 8 for ~5x faster startup.
            const batchSize=8;
            for(let start=0;start<urls.length;start+=batchSize) {
              const batch=urls.slice(start,start+batchSize);
              const buffers=await Promise.all(batch.map(async segUrl=>{
                const response=await providerFetch(segUrl,{signal,headers:SC_HEADERS});
                return boundedBody(response,16*1024*1024);
              }));
              for(let j=0;j<buffers.length;j++) {
                signal.throwIfAborted();
                const buf=buffers[j];
                if(job.downloaded_bytes+buf.length>this.maxBytes)throw new ProviderError('Пісня завелика для завантаження.');
                await writeBufferAt(buf,null);
                job.downloaded_bytes+=buf.length;
                job.progress=Math.min(99,(start+j+1)/urls.length*100);update();
              }
            }
          } else if(mediaSource==='youtube' && !media.singleStream && media.size>0) {
            if(media.size>this.maxBytes)throw new ProviderError('Пісня завелика для завантаження.');
            job.total_bytes=media.size;
            // 1 MiB chunks with up to 4 concurrent range downloads (~4-5x faster than sequential 256 KiB).
            const chunkSize=1024*1024;
            const total=Math.ceil(media.size/chunkSize);
            let nextIndex=0;
            const worker=async()=>{
              while(true) {
                signal.throwIfAborted();
                const i=nextIndex++;
                if(i>=total)return;
                const start=i*chunkSize;
                const end=Math.min(media.size-1,(i+1)*chunkSize-1);
                const response=await providerFetch(media.url,{signal,headers:{range:`bytes=${start}-${end}`}});
                if(response.status!==206)throw new ProviderError('YouTube не надав запитану частину аудіофайлу.');
                let received=0;
                for await(const chunk of response.body) {
                  signal.throwIfAborted();
                  if(job.downloaded_bytes+chunk.length>this.maxBytes)throw new ProviderError('Пісня завелика для завантаження.');
                  await writeBufferAt(chunk,start+received);
                  job.downloaded_bytes+=chunk.length;received+=chunk.length;
                  job.progress=Math.min(99,job.downloaded_bytes/media.size*100);update();
                }
                if(received!==end-start+1)throw new ProviderError('YouTube повернув неповний аудіофрагмент.');
              }
            };
            await Promise.all(Array.from({length:Math.min(4,total)},()=>worker()));
            if(job.downloaded_bytes!==media.size)throw new ProviderError('YouTube повернув неповний аудіофайл.');
          } else await writeResponse(media.url,0,1);
          signal.throwIfAborted();if(job.downloaded_bytes<128)throw new ProviderError('Медіасервіс повернув порожній аудіофайл.');
          job.status='processing';update();
          if(!this.cache)await file.sync();
        } finally { await file.close(); }
      };
      try {
        await executeDownload(false);
      } catch(error) {
        if(!signal.aborted && /HTTP 403\b|YouTube не надав/.test(error?.message||'')) {
          if(temporary){await fs.unlink(temporary).catch(()=>{});temporary=null;}
          await executeDownload(true);
        } else throw error;
      }
      signal.throwIfAborted();
      {
        const probeBuf = Buffer.alloc(32);
        const probeHandle = await fs.open(temporary, 'r');
        try {
          const { bytesRead } = await probeHandle.read(probeBuf, 0, 32, 0);
          const head = probeBuf.subarray(0, bytesRead).toString('utf8').trimStart();
          if (head.startsWith('#EXTM3U') || /^<!doctype|^<html/i.test(head)) {
            throw new ProviderError('Медіасервіс повернув плейлист або сторінку замість аудіофайлу.');
          }
        } finally { await probeHandle.close(); }
      }
      if((job.format==='m4a'||job.format==='mp4') && job.track?.duration > 0) {
        try {
          const headerBuf = Buffer.alloc(32768);
          const handle = await fs.open(temporary, 'r+');
          try {
            const { bytesRead } = await handle.read(headerBuf, 0, 32768, 0);
            if (bytesRead > 32) {
              patchMp4Duration(headerBuf.subarray(0, bytesRead), job.track.duration);
              await handle.write(headerBuf, 0, bytesRead, 0);
            }
          } finally { await handle.close(); }
        } catch {}
      }
      await fs.rename(temporary,finalPath);temporary=null;
      job.status='completed';job.progress=100;job.path=job.file_path=finalPath;job.filename=path.basename(finalPath);job.total_bytes=job.downloaded_bytes;job.eta=0;update();
    } catch(error) {
      job.status=signal.aborted?'cancelled':'failed';job.error=signal.aborted?null:cleanError(error);update();
      if(temporary)await fs.unlink(temporary).catch(()=>{});
    } finally {
      job.resolveDone?.();
    }
  }
  async close() { this.closed=true;for(const job of this.jobs.values())if(ACTIVE.has(job.status))this.cancel(job.id);await Promise.allSettled([...this.tasks]); }
}

class AudioCache {
  constructor(provider,root) {
    this.root=root;
    this.indexFile=path.join(root,'index.json');
    this.queue=new DownloadQueue(provider,root,{maxBytes:256*1024*1024,cache:true});
    this.paths=new Map();this.pending=new Map();this.serial=Promise.resolve();
    this.activeJobId=null;this.prefetchJobId=null;this.prefetchUrl=null;this.indexLoaded=false;
  }
  async loadIndex() {
    if(this.indexLoaded)return;
    this.indexLoaded=true;
    try {
      const saved=JSON.parse(await fs.readFile(this.indexFile,'utf8'));
      if(saved && typeof saved==='object') {
        for(const [url,name] of Object.entries(saved)) {
          if(typeof name==='string' && /^sf-audio-[a-f0-9-]{36}\.(m4a|mp3)$/.test(name)) {
            this.paths.set(url,path.join(this.root,name));
          }
        }
      }
    } catch {}
  }
  saveIndex() {
    const obj={};
    for(const [url,file] of this.paths)obj[url]=path.basename(file);
    fs.mkdir(this.root,{recursive:true}).then(()=>fs.writeFile(this.indexFile,JSON.stringify(obj))).catch(()=>{});
  }
  async getCached(url) {
    await this.loadIndex();
    const cached=this.paths.get(url);
    if(!cached)return null;
    try {
      const handle=await fs.open(cached,'r');
      const probe=Buffer.alloc(32);
      try {
        const {bytesRead}=await handle.read(probe,0,32,0);
        const head=probe.subarray(0,bytesRead).toString('utf8').trimStart();
        if(bytesRead<16 || head.startsWith('#EXTM3U') || /^<!doctype|^<html/i.test(head)) {
          throw new Error('corrupt cache');
        }
      } finally { await handle.close(); }
      const now=new Date();await fs.utimes(cached,now,now);return cached;
    }
    catch {
      await fs.unlink(cached).catch(()=>{});
      this.paths.delete(url);this.saveIndex();return null;
    }
  }
  get(track) {
    if(track?.matched_from && track.match_confirmed!==true)throw new ProviderError('Підтвердьте вибрану відповідність Spotify.','match_required');
    const ref=canonicalURL(track?.url||track?.source_url);
    if(this.pending.has(ref.url))return this.pending.get(ref.url);
    // Cancel any background prefetch or superseded foreground download immediately so the new track starts right away.
    if(this.prefetchJobId && this.prefetchUrl!==ref.url) {
      this.queue.cancel(this.prefetchJobId);
      this.prefetchJobId=null;this.prefetchUrl=null;
    }
    if(this.activeJobId) {
      this.queue.cancel(this.activeJobId);
      this.activeJobId=null;
    }
    const promise=this.serial.then(()=>this.load(track,ref,false));this.serial=promise.catch(()=>{});this.pending.set(ref.url,promise);
    promise.finally(()=>this.pending.delete(ref.url)).catch(()=>{});return promise;
  }
  prefetch(track) {
    if(!track || typeof track!=='object' || track.matched_from)return;
    let ref;try { ref=canonicalURL(track.url||track.source_url); } catch { return; }
    if(ref.source==='spotify' || this.pending.has(ref.url) || this.paths.has(ref.url))return;
    if(this.activeJobId)return;
    if(this.prefetchJobId && this.prefetchUrl===ref.url)return;
    if(this.prefetchJobId) { this.queue.cancel(this.prefetchJobId);this.prefetchJobId=null;this.prefetchUrl=null; }
    this.prefetchUrl=ref.url;
    const promise=this.serial.then(()=>this.load(track,ref,true));
    this.serial=promise.catch(()=>{});
    this.pending.set(ref.url,promise);
    promise.finally(()=>{
      this.pending.delete(ref.url);
      if(this.prefetchUrl===ref.url){this.prefetchJobId=null;this.prefetchUrl=null;}
    }).catch(()=>{});
  }
  async prune(reserve=0) {
    await fs.mkdir(this.root,{recursive:true});const names=await fs.readdir(this.root,{withFileTypes:true});const files=[];
    for(const entry of names) {
      if(!entry.isFile()||!/^sf-audio-[a-f0-9-]{36}\.(m4a|mp3)(\.part)?$/.test(entry.name))continue;
      const file=path.join(this.root,entry.name);const stat=await fs.stat(file).catch(()=>null);
      if(!stat)continue;
      if(entry.name.endsWith('.part')){await fs.unlink(file).catch(()=>{});continue;}
      files.push({file,size:stat.size,time:stat.mtimeMs});
    }
    files.sort((a,b)=>a.time-b.time);let size=files.reduce((sum,file)=>sum+file.size,0);let count=files.length;
    const maxCount=reserve?15:16;
    for(const file of files)if(count>=maxCount||size+reserve>512*1024*1024) {
      try {await fs.unlink(file.file);size-=file.size;count--;for(const [url,cached] of this.paths)if(cached===file.file)this.paths.delete(url);}catch{}
    }
    if(size+reserve>512*1024*1024||count>=maxCount)throw new ProviderError('Не вдалося підготувати аудіо. Спробуйте після завершення поточної пісні.');
  }
  async load(track,ref,isPrefetch=false) {
    const cached=await this.getCached(ref.url);
    if(cached)return cached;
    await this.prune(256*1024*1024);
    const result=this.queue.enqueue(track);const id=result.job.id;
    if(isPrefetch)this.prefetchJobId=id; else this.activeJobId=id;
    const deadline=setTimeout(()=>this.queue.cancel(id),45000);
    try {
      await this.queue.waitFor(id);
      const job=this.queue.get(id);
      if(job?.status==='completed'){this.paths.set(ref.url,job.file_path);this.saveIndex();await this.prune();return job.file_path;}
      throw new ProviderError(job?.error||'Підготовку аудіо скасовано.');
    } finally {
      clearTimeout(deadline);
      if(this.activeJobId===id)this.activeJobId=null;
      if(this.prefetchJobId===id)this.prefetchJobId=null;
    }
  }
  async close() { await this.queue.close(); }
}

export async function handleRequest(provider,frame) {
  let id=null;
  try {
    if(Buffer.byteLength(frame)>MAX_REQUEST_BYTES)invalid('Provider request exceeds 4 MiB.');
    const line=typeof frame==='string'?frame:new TextDecoder('utf-8',{fatal:true}).decode(frame);const request=JSON.parse(line);
    if(!request||typeof request!=='object'||Array.isArray(request))invalid('Provider request must be an object.');
    if(!Number.isSafeInteger(request.id)||request.id<0)invalid('Provider request id must be a nonnegative safe integer.');id=request.id;
    if(typeof request.method!=='string'||!Array.isArray(request.args??[]))invalid('Provider request requires method:string and args:array.');
    const response={id,result:await provider.dispatch(request.method,request.args??[])};
    if(Buffer.byteLength(JSON.stringify(response))>MAX_RESPONSE_BYTES)throw new ProviderError('Provider response exceeds 16 MiB.');return response;
  }catch(error){return {id,result:null,error:{code:error instanceof ProviderError?error.code:((error instanceof SyntaxError || error instanceof TypeError)?'invalid_request':'provider_error'),message:cleanError(error)}};}
}
export async function runWorker() {
  console.log=console.info=console.debug=(...args)=>console.error(...args);
  const flags=process.argv.slice(2);const argument=name=>{const index=flags.indexOf(name);return index<0?null:flags[index+1];};
  const dataDir=path.resolve(argument('--data-dir')||path.join(os.homedir(),'.soundflow','provider'));
  const provider=new MediaProvider(argument('--download-dir')||path.join(os.homedir(),'Music','SoundFlow'),argument('--playback-dir')||path.join(path.dirname(dataDir),'provider-audio'),dataDir);await fs.mkdir(dataDir,{recursive:true});
  // EOF must cancel transfers even while an awaited playback preparation is running.
  process.stdin.once('end',()=>{provider.close().catch(error=>console.error(cleanError(error)));});
  let pending=Buffer.alloc(0);let oversized=false;let requests=Promise.resolve();
  const emit=response=>new Promise((resolve,reject)=>process.stdout.write(`${JSON.stringify(response)}\n`,error=>error?reject(error):resolve()));
  try {
    for await(const chunk of process.stdin) {
      let start=0;
      for(let i=0;i<chunk.length;i++)if(chunk[i]===10) {
        const part=chunk.subarray(start,i);start=i+1;
        if(!oversized && pending.length+part.length<=MAX_REQUEST_BYTES)pending=Buffer.concat([pending,part]);else oversized=true;
        const frame=pending;const tooLarge=oversized;pending=Buffer.alloc(0);oversized=false;
        // Backpressure: bounded stdin frames and exactly one request in flight.
        requests=requests.then(async()=>{if(tooLarge)await emit({id:null,result:null,error:{code:'invalid_request',message:'Provider request exceeds 4 MiB.'}});else if(frame.length)await emit(await handleRequest(provider,frame));});
        await requests;
      }
      const tail=chunk.subarray(start);if(!oversized && pending.length+tail.length<=MAX_REQUEST_BYTES)pending=Buffer.concat([pending,tail]);else {pending=Buffer.alloc(0);oversized=true;}
    }
    await requests;
    if(pending.length || oversized)await emit({id:null,result:null,error:{code:'invalid_request',message:'Truncated provider request.'}});
  } finally { await provider.close(); }
}
const isEntry=typeof __SOUNDFLOW_BUNDLED__!=='undefined' || (process.argv[1] && path.resolve(process.argv[1])===fileURLToPath(import.meta.url));
if(isEntry)runWorker().catch(error=>{console.error(cleanError(error));process.exitCode=1;});

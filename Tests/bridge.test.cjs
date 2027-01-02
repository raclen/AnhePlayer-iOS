const { test } = require('node:test')
const assert = require('node:assert/strict')
const vm = require('node:vm')
const fs = require('node:fs')
const crypto = require('node:crypto')
const path = require('node:path')
const read = p => fs.readFileSync(path.join(__dirname, p), 'utf8')
const bootstrap = read('../AnhePlayer/Resources/lx-bridge.js')
const fixture = read('fixtures/source.js')
const info = { source: 'wy', id: 'wy_9007199254740993', songmid: '9007199254740993', musicId: '9007199254740993', meta: { songId: '9007199254740993', qualitys: [{ type: '128k' }], _qualitys: { '128k': {} } } }

test('下载计划严格取声明交集，只解除明确标记的合成占位', async () => {
  const r = runtime()
  r.run("lx.on('request', ({info}) => 'https://fixture.invalid/' + info.type); lx.send('inited', {sources: {wy: {type:'music', actions:['musicUrl'], qualitys:['320k','flac']}}})")
  const explicit = { ...info, meta: { ...info.meta, qualitys: [{type:'320k',size:'12345'},{type:'flac'}], _qualitys:{} } }
  r.bridge.downloadPlan('known-plan', JSON.stringify(explicit))
  const plan = JSON.parse(r.finished.at(-1)[2])
  assert.equal(plan.selectionKnown, true)
  assert.deepEqual(plan.options.map(o => o.quality), ['320k','flac'])
  assert.equal(plan.options[0].size, '12345')
  r.bridge.downloadPlan('strict-plan', JSON.stringify(info))
  assert.deepEqual(r.finished.at(-1).slice(0, 2), ['strict-plan', false])
  const synthetic = { ...info, meta: { ...info.meta, downloadQualitySynthetic:true } }
  r.bridge.downloadPlan('synthetic-plan', JSON.stringify(synthetic))
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), { selectionKnown:false, options:[] })
  await r.bridge.resolveDownload('synthetic-download', JSON.stringify(synthetic), '320k', '')
  assert.equal(JSON.parse(r.finished.at(-1)[2]).attemptedQuality, '320k')
  assert.equal(synthetic.meta.qualitys[0].type, '128k')
  assert.equal(JSON.parse(r.finished.at(-1)[2]).resolvedQuality, null)
})

test('普通播放不把合成 128k 占位当成唯一可播放音质', async () => {
  const r = runtime()
  r.run("lx.on('request', ({info}) => 'https://fixture.invalid/' + info.type); lx.send('inited', {sources:{wy:{type:'music',actions:['musicUrl'],qualitys:['128k','320k','flac']}}})")
  const synthetic = { ...info, meta: { ...info.meta, downloadQualitySynthetic: true } }
  await r.bridge.resolve('synthetic-playback', JSON.stringify(synthetic), '320k')
  assert.equal(r.finished.at(-1)[1], true)
  assert.equal(r.finished.at(-1)[2], 'https://fixture.invalid/320k')
})

test('下载结果分离请求和音源报告，不传多余字段且不改变普通播放返回协议', async () => {
  const r = runtime()
  r.run("lx.on('request', ({info}) => ({url:'https://fixture.invalid/download',quality:'128k',token:true,attempted:info.type})); lx.send('inited', {sources: {wy: {type:'music',actions:['musicUrl'],qualitys:['128k','320k']}}})")
  const song = { ...info, meta: { ...info.meta, qualitys:[{type:'128k'},{type:'320k'}], _qualitys:{} } }
  await r.bridge.resolveDownload('selected', JSON.stringify(song), '128k', '320k')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {
    url:'https://fixture.invalid/download', requestedQuality:'320k', attemptedQuality:'320k', resolvedQuality:'128k'
  })
  await r.bridge.resolve('normal-play', JSON.stringify(song), '320k')
  assert.deepEqual(r.finished.at(-1), ['normal-play', true, 'https://fixture.invalid/download'])
  const before = r.finished.length
  await r.bridge.resolveDownload('unavailable', JSON.stringify(song), '320k', 'flac')
  assert.equal(r.finished.length, before + 1)
  assert.deepEqual(r.finished.at(-1).slice(0, 2), ['unavailable', false])
})

test('汽水 vid 与 bit_rates 只展开白名单，持久化原件不变', async () => {
  const r = runtime()
  r.run("lx.on('request', ({info}) => {globalThis.qsParams=info.musicInfo;return 'https://fixture.invalid/qs'}); lx.send('inited', {sources: {qishui: {type:'music',actions:['musicUrl'],qualitys:['flac']}}})")
  const song = { ...info, source:'qs', meta:{ ...info.meta, qualitys:[], _qualitys:{} },
    qishui:{vid:'safe_vid',artists:[],bitRates:[{br:320000,size:12345,quality:'high',url:'https://excluded.invalid',token:true},{br:-1,quality:'bad\nvalue'}]} }
  const original = JSON.stringify(song)
  await r.bridge.resolve('qs-metadata', original)
  assert.equal(r.run('qsParams.vid'), 'safe_vid')
  assert.deepEqual(JSON.parse(r.run('JSON.stringify(qsParams.bit_rates)')), [{br:320000,size:12345,quality:'high'}])
  assert.equal(r.run('qsParams.qishui'), undefined)
  assert.equal(JSON.stringify(song), original)
})

test('下载 owner 取消不影响并行播放，迟到下载回调不上报', async () => {
  const r = callbackFixture("() => new Promise(resolve => { lx.request('https://fixture.invalid/resolve', {}, (_, response) => resolve(response.body.url)) })")
  void r.bridge.resolveDownload('cancel-download', JSON.stringify(info), '128k', '128k')
  const playing = r.bridge.resolve('keep-playing', JSON.stringify(info), '128k')
  r.bridge.cancelOwner('cancel-download')
  r.bridge.reply(r.http[0][0], '', JSON.stringify({statusCode:200,body:{url:'https://fixture.invalid/late'}}))
  r.bridge.reply(r.http[1][0], '', JSON.stringify({statusCode:200,body:{url:'https://fixture.invalid/playing'}}))
  await playing
  assert.equal(r.finished.some(row => row[0] === 'cancel-download'), false)
  assert.deepEqual(r.finished.at(-1), ['keep-playing', true, 'https://fixture.invalid/playing'])
})

function runtime(extra = {}) {
  const ctx = vm.createContext({}), finished = [], http = [], ticks = [], cancelled = []
  const owners = new Map()
  const js = vm.runInContext(bootstrap, ctx)({
    finish: (...args) => finished.push(args),
    http: (...args) => { http.push(args); owners.set(args[0], args[3]) },
    timer: (id, _, owner) => { ticks.push(id); owners.set(id, owner) },
    cancel: id => cancelled.push(id),
    md5: value => crypto.createHash('md5').update(value).digest('hex'),
    random: size => crypto.randomBytes(size).toString('base64'),
    aes: () => '!', ...extra
  }, { name: '测试', rawScript: fixture })
  const bridge = {
    ...js,
    reply(id, error, packet) { return js.reply(id, error, packet, owners.get(id)) },
    tick(id) { return js.tick(id, owners.get(id)) }
  }
  return { bridge, ctx, finished, http, ticks, cancelled, run: code => vm.runInContext(code, ctx) }
}

test('默认 320k 自动下载只放宽低档与无交集，显式选质保持严格', async () => {
  const r = runtime()
  r.run(`lx.on('request', ({source, info}) => 'https://fixture.invalid/' + source + '/' + info.musicInfo.meta.songId + '?type=' + info.type);
    lx.send('inited', {sources:{wy:{type:'music',actions:['musicUrl'],qualitys:['128k','320k','flac']}}})`)
  const low = { ...info, meta: { ...info.meta, qualitys:[{type:'128k',size:'1024'}], _qualitys:{} } }
  r.bridge.downloadPlan('auto-low', JSON.stringify(low), '320k')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {selectionKnown:false, options:[{quality:'128k',size:'1024'}]})
  r.bridge.downloadPlan('manual-low', JSON.stringify(low))
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {selectionKnown:true, options:[{quality:'128k',size:'1024'}]})
  const none = { ...info, meta: { ...info.meta, qualitys:[{type:'flac24bit'}], _qualitys:{} } }
  r.bridge.downloadPlan('auto-none', JSON.stringify(none), '320k')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {selectionKnown:false, options:[]})
  r.bridge.downloadPlan('manual-none', JSON.stringify(none))
  assert.deepEqual(r.finished.at(-1).slice(0, 2), ['manual-none', false])
  const unknown = { ...info, meta: { ...info.meta, qualitys:[], _qualitys:{} } }
  r.bridge.downloadPlan('auto-unknown', JSON.stringify(unknown), '320k')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {selectionKnown:false, options:[]})
  await r.bridge.resolveDownload('auto-low-resolve', JSON.stringify(low), '320k', '')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {url:'https://fixture.invalid/wy/9007199254740993?type=128k',
    requestedQuality:null, attemptedQuality:'128k', resolvedQuality:null})
  await r.bridge.resolveDownload('auto-unknown-resolve', JSON.stringify(unknown), '320k', '')
  assert.equal(JSON.parse(r.finished.at(-1)[2]).attemptedQuality, '320k')
  await r.bridge.resolveDownload('manual-low-resolve', JSON.stringify(low), '320k', '128k')
  assert.equal(JSON.parse(r.finished.at(-1)[2]).requestedQuality, '128k')
  const before = r.finished.length
  await r.bridge.resolveDownload('manual-high-resolve', JSON.stringify(low), '320k', '320k')
  assert.equal(r.finished.length, before + 1)
  assert.deepEqual(r.finished.at(-1).slice(0, 2), ['manual-high-resolve', false])
})

test('跨平台 320k 只请求目标档位，保留真实目录参数，不伪造报告', async () => {
  const r = runtime()
  r.run(`let reportMode = '';
    lx.on('request', ({source, info}) => { globalThis.targetParams = info.musicInfo; const url = 'https://fixture.invalid/' + source + '/' + info.musicInfo.meta.songId + '?type=' + info.type;
      if (reportMode === 'quality') return {url, quality:'128k', type:'320k'};
      if (reportMode === 'type') return {url, quality:'unknown', type:'128k'};
      if (reportMode === 'unknown') return {url, quality:'lossless', type:'hi', token:'ignored'};
      return url });
    lx.send('inited', {sources:{
      wy:{type:'music',actions:['musicUrl'],qualitys:['128k','320k']},
      tx:{type:'music',actions:['musicUrl'],qualitys:['128k','320k']},
      kw:{type:'music',actions:['musicUrl'],qualitys:['128k']},
      kg:{type:'music',actions:['musicUrl'],qualitys:[]}
    }})`)
  assert.deepEqual(Array.from(r.bridge.downloadPlatforms('320k')), ['wy','tx','kg'])
  assert.deepEqual(Array.from(r.bridge.downloadPlatforms('128k')), ['wy','tx','kw','kg'])
  const song = { ...info, source:'tx', id:'tx_42', songmid:'42', musicId:'42', types:[{type:'320k'}],
    meta:{ ...info.meta, songId:'42', qualitys:[{type:'320k',size:'100'}], _qualitys:{'320k':{size:'100'}} } }
  const original = JSON.stringify(song)
  await r.bridge.resolveDownloadTarget('target', JSON.stringify(song), '320k')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {url:'https://fixture.invalid/tx/42?type=320k',
    requestedQuality:'320k', attemptedQuality:'320k', resolvedQuality:null})
  assert.equal(r.run('JSON.stringify(targetParams.meta.qualitys)'), JSON.stringify(song.meta.qualitys))
  assert.equal(r.run('JSON.stringify(targetParams.meta._qualitys)'), JSON.stringify(song.meta._qualitys))
  assert.equal(r.run('JSON.stringify(targetParams.types)'), JSON.stringify(song.types))
  assert.equal(r.run('targetParams.meta.songId'), '42')
  assert.equal(JSON.stringify(song), original)
  r.run("reportMode = 'quality'")
  await r.bridge.resolveDownloadTarget('reported-low', JSON.stringify(song), '320k')
  assert.equal(JSON.parse(r.finished.at(-1)[2]).resolvedQuality, '128k')
  r.run("reportMode = 'type'")
  await r.bridge.resolveDownloadTarget('reported-type', JSON.stringify(song), '320k')
  assert.equal(JSON.parse(r.finished.at(-1)[2]).resolvedQuality, '128k')
  r.run("reportMode = 'unknown'")
  await r.bridge.resolveDownloadTarget('reported-unknown', JSON.stringify(song), '320k')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {url:'https://fixture.invalid/tx/42?type=320k',
    requestedQuality:'320k', attemptedQuality:'320k', resolvedQuality:null})
  r.run("reportMode = ''")
  const before = r.finished.length
  await r.bridge.resolveDownloadTarget('not-declared', JSON.stringify({ ...song, source:'kw' }), '320k')
  assert.equal(r.finished.length, before + 1)
  assert.deepEqual(r.finished.at(-1).slice(0, 2), ['not-declared', false])
})

test('跨平台 320k 可试未知档位和合成占位，真实 128k 或无交集不能伪装成未知', async () => {
  const r = runtime()
  r.run("let calls = 0; lx.on('request', ({info}) => { calls++; return 'https://fixture.invalid/' + info.type }); lx.send('inited', {sources:{wy:{type:'music', actions:['musicUrl'], qualitys:['128k','320k']}}})")
  for (const meta of [{ ...info.meta, qualitys:[], _qualitys:{} }, { ...info.meta, downloadQualitySynthetic:true }]) {
    await r.bridge.resolveDownloadTarget('unknown', JSON.stringify({ ...info, meta }), '320k')
    assert.equal(JSON.parse(r.finished.at(-1)[2]).attemptedQuality, '320k')
  }
  for (const type of ['128k', 'flac']) {
    const meta = { ...info.meta, qualitys:[{type, size:'5000000'}], _qualitys:{} }
    await r.bridge.resolveDownloadTarget('incompatible', JSON.stringify({ ...info, meta }), '320k')
    assert.deepEqual(r.finished.at(-1).slice(0, 2), ['incompatible', false])
  }
  assert.equal(r.run('calls'), 2)
})

test('原生桥接口不可调用时立即失败，不执行用户脚本或等待初始化超时', () => {
  for (const name of ['finish', 'http', 'cancel', 'timer', 'md5', 'random', 'aes']) {
    for (const value of [undefined, null, {}, 'private-token']) {
      assert.throws(() => runtime({ [name]: value }), /原生音源桥接口不可调用/)
    }
  }
})

test('解构 on/send、原生随机字节与同步初始化不依赖网络或定时器', () => {
  for (let attempt = 0; attempt < 40; attempt++) {
    const r = runtime()
    assert.equal(r.bridge.initializationState(), 'waiting-declaration')
    r.run(`
      const { EVENT_NAMES, on, send, utils } = globalThis.lx
      const device = utils.buffer.bufToString(utils.crypto.randomBytes(16), 'hex')
      if (device.length !== 32) throw Error('随机字节长度无效')
      on(EVENT_NAMES.request, () => 'https://fixture.invalid/song')
      send(EVENT_NAMES.inited, { sources: {
        kw: { type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac', 'flac24bit'] },
        kg: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
        tx: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
        wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] }
      } })
    `)
    assert.equal(r.bridge.initializationState(), 'ready')
    assert.deepEqual(r.finished, [['init', true, '']])
    assert.equal(r.http.length, 0)
    assert.equal(r.ticks.length, 0)
  }
  const r = runtime()
  r.run("lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'] } } })")
  assert.equal(r.bridge.initializationState(), 'waiting-handler')
  assert.equal(r.finished.length, 0)
})

test('异步初始化、网易云参数、音质交集、请求/回调以及 musicUrl 返回值', async () => {
  const r = runtime(); r.run(fixture)
  assert.equal(r.finished.length, 0); r.bridge.tick(r.ticks[0]); assert.deepEqual(r.finished, [['init', true, '']]); assert.equal(r.bridge.ready(), true)
  const result = r.bridge.resolve('song-1', JSON.stringify(info))
  const [id, url, json] = r.http[0]
  assert.equal(url, 'https://fixture.invalid/resolve')
  assert.deepEqual(JSON.parse(json).form, { id: '9007199254740993', type: '128k' })
  r.bridge.reply(id, '', JSON.stringify({ statusCode: 200, body: { url: 'https://media.invalid/song' } }))
  await result; assert.deepEqual(r.finished[1], ['song-1', true, 'https://media.invalid/song'])
})

function callbackFixture(handler) {
  const r = runtime()
  r.run(`lx.on('request', ${handler});
    lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })`)
  return r
}

test('owner 取消只清理所属 HTTP 和定时器，预取或下载请求仍能返回', async () => {
  const r = callbackFixture(`() => new Promise(resolve => {
    setTimeout(() => { globalThis.oldTickRan = true }, 60000)
    lx.request('https://fixture.invalid/source', {}, (_, response) => resolve(response.body.url))
  })`)
  void r.bridge.resolve('paused-song', JSON.stringify(info))
  const other = r.bridge.resolve('download-or-prefetch', JSON.stringify(info))
  const [old, healthy] = r.http
  r.bridge.cancelOwner('paused-song')
  assert.deepEqual(new Set(r.cancelled), new Set([old[0], r.ticks[0]]))
  assert.equal(r.bridge.reply(old[0], '', '{"body":{"url":"https://media.invalid/late"}}'), true)
  assert.equal(r.bridge.tick(r.ticks[0]), true)
  assert.equal(r.ctx.oldTickRan, undefined)
  r.bridge.reply(healthy[0], '', '{"body":{"url":"https://media.invalid/healthy"}}')
  await other
  assert.deepEqual(r.finished, [['init', true, ''], ['download-or-prefetch', true, 'https://media.invalid/healthy']])
})

test('连续切歌或解析超时释放回调槽，超过 24 次取消后仍可解析', async () => {
  const r = callbackFixture(`() => new Promise(resolve => {
    setTimeout(() => {}, 60000)
    lx.request('https://fixture.invalid/source', {}, (_, response) => resolve(response.body.url))
  })`)
  for (let i = 0; i < 80; i++) {
    const owner = 'cancelled-' + i
    void r.bridge.resolve(owner, JSON.stringify(info))
    r.bridge.cancelOwner(owner)
  }
  const healthy = r.bridge.resolve('healthy', JSON.stringify(info))
  const request = r.http.at(-1)
  assert.equal(request[3], 'healthy')
  assert.equal(r.cancelled.length, 160)
  r.bridge.reply(request[0], '', '{"body":{"url":"https://media.invalid/healthy"}}')
  await healthy
  assert.deepEqual(r.finished, [['init', true, ''], ['healthy', true, 'https://media.invalid/healthy']])
})

test('owner 取消后已经排队的 Promise 成功与失败均不再上报', async () => {
  const r = callbackFixture(`() => new Promise((resolve, reject) => {
    globalThis.complete = resolve; globalThis.fail = reject
  })`)
  const success = r.bridge.resolve('late-success', JSON.stringify(info))
  r.bridge.cancelOwner('late-success'); r.ctx.complete('https://media.invalid/late')
  await success
  const failure = r.bridge.resolve('late-failure', JSON.stringify(info))
  r.bridge.cancelOwner('late-failure'); r.ctx.fail(Error('不要回显'))
  await failure
  assert.deepEqual(r.finished, [['init', true, '']])
})

test('HTTP 回调派生的定时器沿用 owner，取消时不残留迟到异常', () => {
  const r = callbackFixture(`() => new Promise(() => {
    lx.request('https://fixture.invalid/source', {}, () => setTimeout(() => { throw Error('late') }, 60000))
  })`)
  void r.bridge.resolve('song', JSON.stringify(info))
  r.bridge.reply(r.http[0][0], '', '{"body":{}}')
  r.bridge.cancelOwner('song')
  assert.deepEqual(r.cancelled, [r.ticks[0]])
  assert.equal(r.bridge.tick(r.ticks[0]), true)
  assert.deepEqual(r.finished, [['init', true, '']])
})

test('HTTP 错误页触发回调异常，同步告知宿主，不影响并行成功或纯文本响应', async () => {
  const r = callbackFixture(`() => new Promise(resolve => {
    lx.request('https://fixture.invalid/source', {}, (_, response, body) => {
      resolve(response.statusCode === 404 ? body : JSON.parse(body).url)
    })
  })`)
  void r.bridge.resolve('bad', JSON.stringify(info))
  const parallel = r.bridge.resolve('parallel', JSON.stringify(info))
  const plain = r.bridge.resolve('plain', JSON.stringify(info))
  const [bad, good, text] = r.http
  assert.deepEqual(r.http.map(args => args[3]), ['bad', 'parallel', 'plain'])
  const respond = (id, statusCode, body) => r.bridge.reply(id, '', JSON.stringify({ statusCode, body }))
  assert.equal(respond(bad[0], 500, 'Internal Server Error'), false)
  assert.equal(respond(bad[0], 500, 'Internal Server Error'), true)
  assert.equal(respond(good[0], 200, '{"url":"https://fixture.invalid/good"}'), true)
  assert.equal(respond(text[0], 404, 'https://fixture.invalid/text'), true)
  await Promise.all([parallel, plain])
  assert.deepEqual(r.finished, [['init', true, ''], ['parallel', true, 'https://fixture.invalid/good'], ['plain', true, 'https://fixture.invalid/text']])
})

test('异步回调拒绝和 HTTP 回调建立的定时器都保留请求归属', async () => {
  const r = callbackFixture(`({ info }) => new Promise(() => {
    lx.request('https://fixture.invalid/source', {}, info.musicInfo.id === 'async'
      ? async () => { throw Error('不要回显的正文') }
      : () => setTimeout(() => { throw Error('不要回显的定时器异常') }, 0))
  })`)
  void r.bridge.resolve('timer', JSON.stringify(info))
  void r.bridge.resolve('async', JSON.stringify({ ...info, id: 'async' }))
  for (const [id] of r.http) assert.equal(r.bridge.reply(id, '', '{"body":{}}'), true)
  assert.equal(r.ticks.length, 1)
  assert.equal(r.bridge.tick(r.ticks[0]), false)
  assert.equal(r.bridge.tick(r.ticks[0]), true)
  await new Promise(resolve => setImmediate(resolve))
  assert.deepEqual(r.finished, [['init', true, ''], ['async', false, '音源回调出错，请重试或更换脚本。']])
})

test('初始化回调同步抛错优先于已发出的就绪消息', () => {
  const r = runtime()
  r.run(`setTimeout(() => {
    lx.on('request', () => 'https://fixture.invalid/song')
    lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'] } } })
    throw Error('不要回显的异常')
  }, 0)`)
  // Swift 在处理已排队的就绪消息前检查此失败标志。
  assert.equal(r.bridge.tick(r.ticks[0]), false)
  assert.deepEqual(r.finished, [['init', true, '']])
})

test('先声明能力，后异步注册解析回调，只在两者都就绪时确认初始化', () => {
  const r = runtime()
  r.run(`
    lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })
    setTimeout(() => lx.on('request', () => 'https://fixture.invalid/song'), 1)
  `)
  assert.deepEqual(r.finished, []); assert.equal(r.bridge.ready(), false)
  r.bridge.tick(r.ticks[0]); assert.deepEqual(r.finished, [['init', true, '']]); assert.equal(r.bridge.ready(), true)
  r.run("lx.on('request', () => 'https://fixture.invalid/song')")
  assert.equal(r.finished.length, 1)
})

test('只导出已就绪且声明 musicUrl 的平台，保持 bridge 能力顺序', () => {
  const r = runtime()
  r.run(`
    lx.on('request', () => 'https://fixture.invalid/song')
    lx.send('inited', { sources: {
      qs: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
      tx: { type: 'radio', actions: ['musicUrl'], qualitys: ['128k'] },
      kg: { type: 'music', actions: ['search'], qualitys: ['128k'] },
      wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
      kw: { type: 'music', actions: ['musicUrl'], qualitys: ['flac'] }
    } })
  `)
  assert.deepEqual(Array.from(r.bridge.supportedPlatforms()), ['wy', 'kw', 'qs'])
})

test('错误平台或初始化失败不能成为已启用音源', () => {
  for (const init of [{ sources: { mg: { type: 'music', actions: ['musicUrl'] } } }, { status: false, sources: { wy: { type: 'music', actions: ['musicUrl'] } } }, { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['unknown'] } } }]) {
    const r = runtime(); r.run(`lx.send('inited', ${JSON.stringify(init)})`); assert.equal(r.finished[0][1], false); assert.equal(r.bridge.ready(), false)
  }
  const r = runtime(); r.run("lx.send('inited',{sources:{wy:{type:'music',actions:['musicUrl']}}})"); assert.equal(r.bridge.ready(), false)
  assert.deepEqual(r.finished, [])
  const failure = runtime(); failure.run("lx.send('inited', {status:false, message:'private-token'})")
  assert.equal(failure.finished[0][1], false)
  assert.match(failure.finished[0][2], /报告初始化失败/)
  assert.doesNotMatch(failure.finished[0][2], /private-token/)
})

test('HTTP 播放地址原样交给原生端，不由桥发起播放请求', async () => {
  const r = runtime(); r.run(fixture); r.bridge.tick(r.ticks[0]); const done = r.bridge.resolve('a', JSON.stringify(info))
  const url = 'http://media.invalid/a%2Fb.mp3?sig=a%2Bb%2Fc'
  r.bridge.reply(r.http[0][0], '', JSON.stringify({ statusCode: 200, body: { url } }))
  await done; assert.deepEqual(r.finished[1], ['a', true, url]); assert.equal(r.http.length, 1)
})

test('QQ 音乐使用独立平台能力与字符串 MID，不借用网易云解析', async () => {
  const r = runtime()
  r.run(`
    lx.on('request', ({ source, action, info }) => {
      if (source !== 'tx' || action !== 'musicUrl' || info.type !== '128k' ||
          info.musicInfo.mid !== '001AbC' || info.musicInfo.songmid !== '001AbC') throw Error('bad arguments')
      return 'https://media.invalid/qq.mp3'
    })
    lx.send('inited', { sources: { tx: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })
  `)
  assert.deepEqual(r.finished[0], ['init', true, ''])
  await r.bridge.resolve('qq', JSON.stringify({ ...info, source: 'tx', mid: '001AbC', songmid: '001AbC' }))
  assert.deepEqual(r.finished[1], ['qq', true, 'https://media.invalid/qq.mp3'])
  await r.bridge.resolve('wy', JSON.stringify(info))
  assert.equal(r.finished[2][1], false)
  assert.match(r.finished[2][2], /不支持 网易云/)
})

test('聚合音源只为具有共同音质的平台启用解析', async () => {
  const r = runtime()
  r.run(`
    lx.on('request', () => 'https://media.invalid/fixture.mp3')
    lx.send('inited', { sources: {
      wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
      tx: { type: 'music', actions: ['musicUrl'], qualitys: ['flac'] }
    } })
  `)
  assert.equal(r.bridge.ready(), true)
  await r.bridge.resolve('tx', JSON.stringify({ ...info, source: 'tx' }))
  await r.bridge.resolve('wy', JSON.stringify(info))
  assert.equal(r.finished[1][1], false)
  assert.equal(r.finished[2][1], true)
})

test('酷我匹配目录与脚本共有的音质，酷狗保留原平台的 hash', async () => {
  const r = runtime()
  const hash = '0123456789abcdef0123456789abcdef'
  r.run(`
    lx.on('request', ({ source, action, info }) => {
      if (action !== 'musicUrl') throw Error('bad action')
      if (source === 'kw' && info.type === '320k' && info.musicInfo.songmid === '0007') return 'https://media.invalid/kw.mp3'
      if (source === 'kg' && info.type === '128k' && info.musicInfo.hash === '${hash}') return 'https://media.invalid/kg.mp3'
      throw Error('bad arguments')
    })
    lx.send('inited', { sources: {
      kw: { type: 'music', actions: ['musicUrl'], qualitys: ['320k'] },
      kg: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] }
    } })
  `)
  assert.deepEqual(r.finished[0], ['init', true, ''])
  await r.bridge.resolve('kw', JSON.stringify({ ...info, source: 'kw', songmid: '0007', meta: { qualitys: [{ type: '128k' }, { type: '320k' }], _qualitys: {} } }))
  await r.bridge.resolve('kg', JSON.stringify({ ...info, source: 'kg', hash }))
  assert.deepEqual(r.finished.slice(1), [['kw', true, 'https://media.invalid/kw.mp3'], ['kg', true, 'https://media.invalid/kg.mp3']])
})

test('汽水别名按脚本声明路由，展开安全目录字段，不伪造播放凭据或音质列表', async () => {
  const id = '9876543210987654321'
  const track = { source: 'qs', id: 'qs_' + id, songmid: id, name: '测试', singer: '甲', interval: '02:03',
    meta: { songId: id, albumName: '测试集', albumId: '009', qualitys: [], _qualitys: {}, picUrl: 'https://p3-luna.douyinpic.com/img/cover.png' },
    qishui: { artists: [{ id: '007', name: '甲' }], duration: 123.456 } }
  for (const [declared, source, type] of [
    [{ qishui: ['flac'] }, 'qishui', 'flac'], [{ qs: [] }, 'qs', '320k'],
    [{ qishui: ['flac'], qs: ['128k', '320k'] }, 'qs', '320k']
  ]) {
    const r = runtime()
    const sources = Object.fromEntries(Object.entries(declared).map(([name, qualitys]) => [name, { type: 'music', actions: ['musicUrl'], qualitys }]))
    r.run(`
      lx.on('request', request => {
        lx.request('https://fixture.invalid/qishui', { body: request }, () => {})
        return 'https://media.invalid/qs.mp3'
      })
      lx.send('inited', { sources: ${JSON.stringify(sources)} })
    `)
    await r.bridge.resolve('qs', JSON.stringify(track))
    assert.deepEqual(r.finished, [['init', true, ''], ['qs', true, 'https://media.invalid/qs.mp3']])
    const { body: request } = JSON.parse(r.http[0][2])
    assert.equal(request.action, 'musicUrl')
    assert.equal(request.source, source)
    assert.equal(request.info.type, type)
    const { qishui, ...common } = track
    assert.deepEqual(request.info.musicInfo, { ...common, id, songId: id, source, albumName: '测试集',
      artists: qishui.artists, duration: 123.456, album: { id: '009', name: '测试集', url_cover: track.meta.picUrl } })
    await r.bridge.resolve('wy', JSON.stringify(info))
    assert.match(r.finished[2][2], /不支持 网易云/)
    assert.equal(r.http.length, 1)
  }
  const r = runtime(); r.run(fixture); r.bridge.tick(r.ticks[0])
  await r.bridge.resolve('qs', JSON.stringify(track))
  assert.match(r.finished[1][2], /不支持 汽水音乐/)
  assert.equal(r.http.length, 0)
})

test('不透传错误正文或 token，不接收非网络地址或异常播放结果', async () => {
  for (const payload of ['file:///private/song', 'ftp://unsafe.invalid/a', '//unsafe.invalid/a', { url: 'file:///private/song' }, 'https://unsafe.invalid/' + 'a'.repeat(8192), 'error']) {
    const r = runtime(); r.run(fixture); r.bridge.tick(r.ticks[0]); const done = r.bridge.resolve('a', JSON.stringify(info))
    r.bridge.reply(r.http[0][0], payload === 'error' ? 'secret-value' : '', JSON.stringify({ statusCode: 200, body: { url: payload } }))
    await done; assert.equal(r.finished[1][1], false); assert.doesNotMatch(r.finished[1][2], /secret-value|unsafe|private/)
  }
})

test('播放音质优先匹配偏好，向下回退，无共同项不调用脚本', async () => {
  const r = runtime()
  r.run(`
    lx.on('request', ({ source, info }) => 'https://media.invalid/' + source + '/' + info.type)
    lx.send('inited', { sources: {
      kw: { type: 'music', actions: ['musicUrl'], qualitys: ['flac24bit', '320k', '128k'] },
      qishui: { type: 'music', actions: ['musicUrl'], qualitys: ['320k', '128k'] }
    } })
  `)
  const track = (source, types) => JSON.stringify({ ...info, source,
    meta: { ...info.meta, qualitys: types.map(type => ({ type })), _qualitys: {} } })
  const common = ['128k', '320k', 'flac', 'flac24bit']
  await r.bridge.resolve('default', track('kw', common))
  await r.bridge.resolve('lossless', track('kw', common), 'flac')
  await r.bridge.resolve('hires', track('kw', common), 'flac24bit')
  await r.bridge.resolve('up', track('kw', ['320k', 'flac24bit']), '128k')
  await r.bridge.resolve('qs-128', track('qs', []), '128k')
  await r.bridge.resolve('qs-flac', track('qs', []), 'flac')
  await r.bridge.resolve('no', track('kw', ['flac']), '320k')
  assert.deepEqual(r.finished.slice(1, -1).map(row => row[2]), [
    'https://media.invalid/kw/320k', 'https://media.invalid/kw/320k', 'https://media.invalid/kw/flac24bit',
    'https://media.invalid/kw/320k', 'https://media.invalid/qishui/128k', 'https://media.invalid/qishui/320k'
  ])
  assert.deepEqual(r.finished.at(-1), ['no', false, '当前歌曲与音源没有共同音质。'])
})

test('无共同音质时不发网络请求', async () => {
  const r = runtime(); r.run(fixture); r.bridge.tick(r.ticks[0]); await r.bridge.resolve('q', JSON.stringify({ ...info, meta: { qualitys: [{type:'flac'}], _qualitys: {} } }))
  assert.equal(r.http.length, 0); assert.equal(r.finished[1][1], false)
})

test('取消请求或定时器后，迟到的回调不会执行', () => {
  const r = runtime(); r.run("lx.request('https://fixture.invalid',{},()=>{throw 'unexpected'})(); const id=setTimeout(()=>{throw 'unexpected'},10); clearTimeout(id)")
  r.bridge.reply(r.http[0][0], 'cancel', ''); r.bridge.tick(r.ticks[0]); assert.equal(r.cancelled.length, 2)
})

test('二进制与 UTF-8 在脚本边界往返不损坏', () => {
  const r = runtime()
  assert.equal(r.run("lx.utils.buffer.bufToString(lx.utils.buffer.from('音乐 🎶'))"), '音乐 🎶')
  assert.equal(r.run("lx.utils.buffer.bufToString(lx.utils.buffer.from('/wCA','base64'),'hex')"), 'ff0080')
  assert.equal(r.run("lx.utils.buffer.bufToString(lx.utils.buffer.from('ff0080','hex'),'base64')"), '/wCA')
})

test('updateAlert 只发送一次并过滤非 http(s) 链接', () => {
  const alerts = []
  const r = runtime({ updateAlert: (log, url) => alerts.push({ log, url }) })
  r.run(`
    lx.send('updateAlert', { log: '修复接口', updateUrl: 'https://fixture.invalid/v2.js' })
    lx.send('updateAlert', { log: '重复通知' })
  `)
  assert.deepEqual(alerts, [{ log: '修复接口', url: 'https://fixture.invalid/v2.js' }])

  const unsafeAlerts = []
  const rUnsafe = runtime({ updateAlert: (log, url) => unsafeAlerts.push({ log, url }) })
  rUnsafe.run("lx.send('updateAlert', { log: '仅说明', updateUrl: 'javascript:alert(1)' })")
  assert.deepEqual(unsafeAlerts, [{ log: '仅说明', url: '' }])
})

test('musicUrl 返回 ekey 时透传，非法字段被拒绝且普通 URL 协议不变', async () => {
  const r = runtime()
  r.run(`lx.on('request', ({info}) => {
    const id = info.musicInfo.id
    if (id === 'nested') return { data: { url: 'https://fixture.invalid/c.mflac', ek: 'NESTED_EK' } }
    if (id === 'alias') return { url: 'https://fixture.invalid/a.mflac', key: 'ALIAS_KEY' }
    if (id === 'bad-key') return { url: 'https://fixture.invalid/b.mflac', ekey: 123 }
    if (id === 'too-long') return { url: 'https://fixture.invalid/b.mflac', ekey: 'A'.repeat(5000) }
    return { url: 'https://fixture.invalid/q.mflac', ekey: '  EKEY_VAL  ' }
  }); lx.send('inited', {sources: {wy: {type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k']}}})`)
  const song = { ...info, meta: { ...info.meta, qualitys: [{ type: '128k' }, { type: '320k' }], _qualitys: {} } }

  await r.bridge.resolve('qmc-play', JSON.stringify(song), '320k')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), { url: 'https://fixture.invalid/q.mflac', ekey: 'EKEY_VAL' })
  const playableStart = r.finished.length
  for (const id of ['nested', 'alias', 'bad-key', 'too-long']) {
    await r.bridge.resolve('qmc-' + id, JSON.stringify({ ...song, id }), '320k')
  }
  assert.deepEqual(JSON.parse(r.finished[playableStart][2]), { url: 'https://fixture.invalid/c.mflac', ekey: 'NESTED_EK' })
  assert.deepEqual(JSON.parse(r.finished[playableStart + 1][2]), { url: 'https://fixture.invalid/a.mflac', ekey: 'ALIAS_KEY' })
  assert.equal(r.finished[playableStart + 2][1], false)
  assert.equal(r.finished[playableStart + 3][1], false)

  await r.bridge.resolveDownload('qmc-download', JSON.stringify(song), '320k', '')
  assert.deepEqual(JSON.parse(r.finished.at(-1)[2]), {
    url: 'https://fixture.invalid/q.mflac', requestedQuality: null, attemptedQuality: '320k', resolvedQuality: null, ekey: 'EKEY_VAL'
  })
})

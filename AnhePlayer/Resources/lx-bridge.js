// 此函数返回给原生端；导入的脚本只得到 lx，不得到文件、界面或系统账户对象。
(function (host, meta) {
  'use strict'
  // 原生互操作失败应在执行用户脚本前明确报错，不能被 async send 转成笼统超时。
  for (const name of ['finish', 'http', 'cancel', 'timer', 'md5', 'random', 'aes']) {
    if (!host || typeof host[name] !== 'function') throw new Error('原生音源桥接口不可调用')
  }
  const events = Object.freeze({ request: 'request', inited: 'inited', updateAlert: 'updateAlert' })
  const callbacks = new Map(), timers = new Map(), resolutions = new Map(), platforms = new Map([
    ['wy', '网易云'], ['tx', 'QQ 音乐'], ['kw', '酷我'], ['kg', '酷狗'], ['qs', '汽水音乐'], ['qishui', '汽水音乐']
  ])
  const isQishui = source => source === 'qs' || source === 'qishui'
  const knownQualities = ['128k', '320k', 'flac', 'flac24bit']
  function matchingQuality(available, preferred) {
    const index = knownQualities.indexOf(preferred)
    const order = [...knownQualities.slice(0, index + 1).reverse(), ...knownQualities.slice(index + 1)]
    // 先尝试偏好和更低的音质。只有没有可降级的共同项时，才选择最接近的更高音质。
    return order.find(quality => available.includes(quality))
  }
  function qualityEntries(musicInfo) {
    const entries = new Map()
    const meta = musicInfo?.meta ?? {}
    for (const row of Array.isArray(meta.qualitys) ? meta.qualitys : []) {
      if (typeof row?.type === 'string') entries.set(row.type, { ...row })
    }
    for (const [type, row] of Object.entries(meta._qualitys ?? {})) {
      entries.set(type, { ...entries.get(type), ...row })
    }
    return entries
  }
  const detailedQuality = row => ['size', 'hash'].some(key => typeof row?.[key] === 'string' && row[key].trim())
  function isSyntheticQuality(musicInfo) {
    if (musicInfo?.meta?.downloadQualitySynthetic !== true) return false
    const entries = qualityEntries(musicInfo)
    return entries.size === 1 && entries.has('128k') && !detailedQuality(entries.get('128k'))
  }
  function downloadOptions(musicInfo, qualities, automaticTarget = false) {
    const entries = qualityEntries(musicInfo)
    // 只有目录适配器明确标记的合成占位才可解除；旧记录或真实声明继续严格取交集。
    if (isSyntheticQuality(musicInfo)) entries.clear()
    const common = knownQualities.filter(type => entries.has(type) && (!qualities.length || qualities.includes(type)))
    // 目录已有声明时始终严格取交集；未知档位并不允许绕过已声明的不兼容档位。
    // 自动下载 320k 时，无交集留给原生端尝试跨平台；显式选质仍严格取交集。
    if (entries.size && !common.length && !automaticTarget) fail('当前歌曲与音源没有共同音质。')
    const selectionKnown = entries.size > 1 || (entries.size === 1 &&
      ([...entries.keys()][0] !== '128k' || detailedQuality(entries.get('128k'))))
    const automatic = automaticTarget && (!common.length || (common.length === 1 && common[0] === '128k'))
    return { selectionKnown: selectionKnown && !automatic, options: common.map(quality => ({ quality,
      size: typeof entries.get(quality)?.size === 'string' ? entries.get(quality).size.slice(0, 32) : null })) }
  }
  function downloadType(plan, qualities, preferred, requested) {
    const common = plan.options.map(option => option.quality)
    if (requested) {
      if (!common.includes(requested)) fail('所选下载音质不在歌曲与音源的共同档位中。')
      return requested
    }
    if (common.length) return matchingQuality(common, preferred)
    // 没有目录档位时只请求脚本可用默认档位；不伪造选项或实际音质。
    return qualities.length ? matchingQuality(qualities, preferred) || qualities[0] : preferred
  }
  let serial = 0, handler, capabilities, initialized = false, readySent = false, updateAlertSent = false
  let activeOwner = ''
  const next = () => String(++serial)
  const ownerForCallback = () => activeOwner || (readySent ? '' : 'init')
  const callbackFailure = owner => owner === 'init'
    ? '脚本在初始化回调中出错，请检查音源版本或兼容性。'
    : '音源回调出错，请重试或更换脚本。'

  // 只在同步调用期间设置归属，HTTP 和定时器注册时保存下来，不会串到另一首歌。
  function withOwner(owner, run) {
    const previous = activeOwner
    activeOwner = owner
    try { return run() } finally { activeOwner = previous }
  }
  function dispatchCallback(owner, run) {
    try {
      const result = withOwner(owner, run)
      if (result != null && typeof result.then === 'function') {
        Promise.resolve(result).catch(() => { if (owner) host.finish(owner, false, callbackFailure(owner)) })
      }
      return true
    } catch (_) {
      // Swift 立即结束所属请求。在初始化阶段，这也优先于同步回调里已排队的就绪消息。
      return false
    }
  }

  function fail(message) { throw new Error(message) }
  function finishInitIfReady() {
    // 声明和注册可以分别由不同的异步回调完成。
    if (readySent || !capabilities || typeof handler !== 'function') return
    readySent = true
    host.finish('init', true, '')
  }
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  function bufferFrom(value, encoding = 'utf8') {
    if (Array.isArray(value) || ArrayBuffer.isView(value) || value instanceof ArrayBuffer) return new Uint8Array(value)
    if (typeof value !== 'string') fail('buffer 类型不受支持')
    if (encoding === 'base64') {
      const s = value.replace(/\s/g, '').replace(/=+$/, '')
      const bytes = []; let bits = 0, n = 0
      for (const char of s) {
        const i = alphabet.indexOf(char); if (i < 0) fail('base64 无效')
        n = (n << 6) | i; bits += 6
        if (bits >= 8) { bits -= 8; bytes.push((n >> bits) & 255) }
      }
      return Uint8Array.from(bytes)
    }
    if (encoding === 'hex') {
      if (!/^(?:[\da-f]{2})*$/i.test(value)) fail('hex 无效')
      return Uint8Array.from(value.match(/../g) || [], n => parseInt(n, 16))
    }
    if (encoding === 'binary') return Uint8Array.from(value, c => c.charCodeAt(0) & 255)
    return Uint8Array.from(unescape(encodeURIComponent(value)), c => c.charCodeAt(0))
  }
  function bufToString(value, encoding = 'utf8') {
    const b = bufferFrom(value)
    if (encoding === 'hex') return Array.from(b, n => n.toString(16).padStart(2, '0')).join('')
    if (encoding === 'base64') {
      let out = ''
      for (let i = 0; i < b.length; i += 3) {
        const n = b[i] << 16 | (b[i + 1] || 0) << 8 | (b[i + 2] || 0)
        out += alphabet[n >> 18] + alphabet[n >> 12 & 63] + (i + 1 < b.length ? alphabet[n >> 6 & 63] : '=') + (i + 2 < b.length ? alphabet[n & 63] : '=')
      }
      return out
    }
    const raw = Array.from(b, n => String.fromCharCode(n)).join('')
    return encoding === 'binary' ? raw : decodeURIComponent(escape(raw))
  }
  const b64 = value => bufToString(bufferFrom(value), 'base64')
  const crypto = Object.freeze({
    md5: s => host.md5(String(s)),
    randomBytes(size) {
      if (!Number.isInteger(size) || size < 0 || size > 65536) fail('随机字节数无效')
      return bufferFrom(host.random(size), 'base64')
    },
    aesEncrypt(data, mode, key, iv) {
      const result = host.aes(b64(data), String(mode), b64(key), iv == null ? '' : b64(iv))
      if (result === '!') fail('AES 参数或模式不受支持')
      return bufferFrom(result, 'base64')
    },
    rsaEncrypt() { fail('首版不支持 RSA') }
  })
  const lx = {
    EVENT_NAMES: events, version: '2.0.0', env: 'mobile', currentScriptInfo: Object.freeze(meta),
    utils: Object.freeze({ buffer: Object.freeze({ from: bufferFrom, bufToString }), crypto }),
    async on(event, fn) {
      if (event !== events.request || typeof fn !== 'function') fail('无效的音源事件')
      handler = fn
      finishInitIfReady()
    },
    async send(event, data) {
      if (event === events.updateAlert) {
        if (updateAlertSent) return
        const log = typeof data?.log === 'string' ? data.log.trim() : ''
        if (!log) return
        updateAlertSent = true
        const rawUrl = typeof data?.updateUrl === 'string' ? data.updateUrl.trim() : ''
        const safeUrl = /^https?:\/\/[^\s$.?#][^\s]*$/i.test(rawUrl) && rawUrl.length <= 1024 ? rawUrl : ''
        if (typeof host.updateAlert === 'function') {
          host.updateAlert(log.length > 1024 ? log.slice(0, 1024) + '...' : log, safeUrl)
        }
        return
      }
      if (event !== events.inited || initialized) fail('无效的音源初始化事件')
      initialized = true
      if (data?.status === false) {
        host.finish('init', false, '脚本报告初始化失败。请检查音源版本或网络后重试。'); return
      }
      const supported = new Map()
      let hasPlaybackSource = false
      for (const source of platforms.keys()) {
        const entry = data?.sources?.[source]
        if (!entry || entry.type !== 'music' || !Array.isArray(entry.actions) || !entry.actions.includes('musicUrl')) continue
        hasPlaybackSource = true
        const declared = Array.isArray(entry.qualitys) ? entry.qualitys.filter(q => typeof q === 'string') : []
        // 文件歌单也可提供无损音质，具体交集等拿到曲目再判断。
        if (isQishui(source) || !declared.length || declared.some(quality => knownQualities.includes(quality))) supported.set(source, declared)
      }
      if (!supported.size) {
        host.finish('init', false, hasPlaybackSource ? '此音源未声明任何受支持的音质。' : '此音源未声明任一受支持平台的 musicUrl 能力。'); return
      }
      capabilities = supported
      finishInitIfReady()
    },
    request(url, options, callback) {
      if (typeof callback !== 'function' || callbacks.size >= 24) fail('音源请求无效或过多')
      const id = next(), json = JSON.stringify(options || {})
      if (json.length > 2 * 1024 * 1024) fail('音源请求过大')
      const owner = ownerForCallback()
      callbacks.set(id, { run: callback, owner }); host.http(id, String(url), json, owner)
      return () => { if (callbacks.delete(id)) host.cancel(id) }
    }
  }
  Object.defineProperty(globalThis, 'lx', { value: Object.freeze(lx) })
  globalThis.console = Object.freeze({ log() {}, info() {}, warn() {}, error() {}, debug() {} })
  globalThis.setTimeout = (fn, ms, ...args) => {
    if (typeof fn !== 'function' || timers.size >= 64) fail('音源定时器无效或过多')
    const id = next(), owner = ownerForCallback()
    timers.set(id, { run: () => fn(...args), owner }); host.timer(id, Math.max(0, Math.min(Number(ms) || 0, 60000)), owner); return id
  }
  globalThis.clearTimeout = id => { if (timers.delete(String(id))) host.cancel(String(id)) }
  return {
    ready() { return !!capabilities && typeof handler === 'function' },
    supportedPlatforms() { return capabilities ? [...capabilities.keys()] : [] },
    downloadPlatforms(target) {
      const preferred = knownQualities.includes(target) ? target : '320k'
      return capabilities ? [...capabilities.keys()].filter(source => {
        const qualities = capabilities.get(source)
        return !qualities.length || qualities.includes(preferred)
      }) : []
    },
    initializationState() {
      if (!capabilities) return 'waiting-declaration'
      return typeof handler === 'function' ? 'ready' : 'waiting-handler'
    },
    cancelOwner(owner) {
      const operation = resolutions.get(owner)
      if (operation) { operation.cancelled = true; resolutions.delete(owner) }
      for (const collection of [callbacks, timers]) {
        for (const [id, value] of collection) {
          if (value.owner === owner) { collection.delete(id); host.cancel(id) }
        }
      }
    },
    tick(id, owner) {
      const fn = timers.get(id); timers.delete(id)
      return !fn || dispatchCallback(owner, fn.run)
    },
    reply(id, error, json, owner) {
      const cb = callbacks.get(id); callbacks.delete(id); if (!cb) return true
      return dispatchCallback(owner, () => {
        if (error) return cb.run(new Error(error), null, null)
        const resp = JSON.parse(json)
        return cb.run(null, resp, resp.body)
      })
    },
    downloadPlan(id, json, automaticTarget) {
      try {
        if (!capabilities || !handler) fail('音源尚未就绪')
        const musicInfo = JSON.parse(json), source = musicInfo.source
        const scriptSource = isQishui(source) ? (capabilities.has('qs') ? 'qs' : 'qishui') : source
        const qualities = capabilities.get(scriptSource)
        if (!qualities) fail('当前音源不支持此歌曲来源。')
        host.finish(id, true, JSON.stringify(downloadOptions(musicInfo, qualities, automaticTarget === '320k')))
      } catch (_) { host.finish(id, false, '无法选择下载音质：歌曲与音源没有共同档位，或音源尚未就绪。') }
    },
    resolveDownload(id, json, qualityPreference, requestedQuality) {
      return this.resolve(id, json, qualityPreference, true, requestedQuality)
    },
    // 跨平台候选沿用自己的目录参数。未知档位可请求目标，但不能当成音源报告或实测。
    resolveDownloadTarget(id, json, target) {
      return this.resolve(id, json, target, true, target, true)
    },
    async resolve(id, json, qualityPreference, download = false, requestedQuality = '', targetOnly = false) {
      const operation = { cancelled: false }
      resolutions.set(id, operation)
      try {
        if (!capabilities || !handler) fail('音源尚未就绪')
        let musicInfo = JSON.parse(json)
        const { source, meta } = musicInfo
        const syntheticQuality = isSyntheticQuality(musicInfo)
        const preferred = knownQualities.includes(qualityPreference) ? qualityPreference : '320k'
        const qishui = isQishui(source)
        const scriptSource = qishui ? (capabilities.has('qs') ? 'qs' : 'qishui') : source
        const qualities = capabilities.get(scriptSource)
        if (!qualities) {
          const platform = platforms.get(source)
          host.finish(id, false, platform ? `当前音源不支持 ${platform} 的播放，请切换兼容音源。` : '此平台尚不支持播放。'); return
        }
        let type
        const plan = download ? downloadOptions(musicInfo, qualities) : null
        if (download) {
          if (targetOnly && !plan.options.length) {
            // downloadOptions 已拒绝真实声明无交集的曲目；此处只剩未知档位或合成占位。
            if (qualities.length && !qualities.includes(preferred)) fail('音源不支持目标下载音质。')
            type = preferred
          } else type = downloadType(plan, qualities, preferred, requestedQuality)
        }
        if (qishui) {
          const { qishui: fields, ...common } = musicInfo
          const id = meta.songId
          // 只在脚本边界展开目录字段。汽水没有目录音质，只按脚本声明匹配。
          if (!download) type = qualities.length ? matchingQuality(qualities, preferred) ?? qualities[0] : preferred
          musicInfo = { ...common, source: scriptSource, id, songId: id, albumName: meta.albumName,
            artists: fields?.artists ?? [], album: { name: meta.albumName } }
          if (meta.albumId != null) musicInfo.album.id = meta.albumId
          if (meta.picUrl != null) musicInfo.album.url_cover = meta.picUrl
          if (fields?.duration != null) musicInfo.duration = fields.duration
          if (typeof fields?.vid === 'string' && fields.vid.length <= 512) musicInfo.vid = fields.vid
          if (Array.isArray(fields?.bitRates)) {
            musicInfo.bit_rates = fields.bitRates.slice(0, 32).map(row => {
              const safe = {}
              if (Number.isSafeInteger(row?.br) && row.br >= 0 && row.br <= 10000000) safe.br = row.br
              if (Number.isSafeInteger(row?.size) && row.size >= 0 && row.size <= 21474836480) safe.size = row.size
              if (typeof row?.quality === 'string' && /^[\x21-\x7e]{1,64}$/.test(row.quality)) safe.quality = row.quality
              return safe
            }).filter(row => Object.keys(row).length)
          }
        } else {
          const available = syntheticQuality ? [] : [...meta.qualitys.map(q => q.type), ...Object.keys(meta._qualitys)]
          const allowed = qualities.length
            ? (available.length ? qualities.filter(quality => available.includes(quality)) : (syntheticQuality ? qualities : []))
            : available
          if (!download) type = matchingQuality(allowed, preferred)
          if (musicInfo.lxFile) {
            const { lxFile, ...common } = musicInfo
            const fields = { albumName: meta.albumName, types: meta.qualitys, _types: meta._qualitys, typeUrl: {} }
            if (meta.albumId != null) fields.albumId = meta.albumId
            if (meta.picUrl != null) fields.img = meta.picUrl
            const extra = { ...meta }
            if (source === 'tx') {
              if (lxFile.numericSongID != null) { fields.songId = lxFile.numericSongID; extra.id = fields.songId }
              for (const key of ['strMediaMid', 'albumMid']) {
                if (lxFile[key] != null) fields[key] = extra[key] = lxFile[key]
              }
            } else if (source === 'kg') {
              extra.hash = common.hash
              if (lxFile.albumAudioId != null) fields.albumAudioId = extra.albumAudioId = lxFile.albumAudioId
            } else if (source === 'kw') fields.rid = common.songmid
            musicInfo = { ...common, ...fields, meta: extra }
          }
        }
        if (!type) { host.finish(id, false, '当前歌曲与音源没有共同音质。'); return }
        const { downloadQualitySynthetic, ...scriptMeta } = musicInfo.meta
        if (syntheticQuality) {
          scriptMeta.qualitys = []; scriptMeta._qualitys = {}
          if (musicInfo.types) musicInfo.types = []
          if (musicInfo._types) musicInfo._types = {}
        }
        musicInfo = { ...musicInfo, meta: scriptMeta }
        const result = await withOwner(id, () => handler.call(lx, { source: scriptSource, action: 'musicUrl', info: { type, musicInfo } }))
        if (operation.cancelled) return
        const payload = result && typeof result === 'object'
          ? (result.data && typeof result.data === 'object' && typeof result.url !== 'string' ? result.data : result)
          : null
        const url = payload ? payload.url : result
        const rawEkey = payload ? (payload.ekey ?? payload.key ?? payload.ek) : null
        let ekey = null
        if (rawEkey != null && rawEkey !== '') {
          if (typeof rawEkey !== 'string' || rawEkey.length > 4096 || !rawEkey.trim()) {
            host.finish(id, false, '音源返回的 QMC 密钥无效。'); return
          }
          ekey = rawEkey.trim()
        }
        // HTTP 播放地址只交给原生端做 HTTPS 升级，不在脚本桥里请求。
        if (typeof url !== 'string' || url.length > 8192 || !/^https?:\/\//i.test(url)) {
          host.finish(id, false, '音源未返回有效的网络播放地址。'); return
        }
        // 报告档位优先 quality（PC），兼容 type（部分 LX）；未知值忽略，URL 永不充当实测。
        // attemptedQuality 仅为传入脚本的请求档位。
        if (download) {
          const reported = [payload?.quality, payload?.type]
            .map(value => typeof value === 'string' && value.length <= 32 ? value.trim().toLowerCase() : '')
            .find(value => knownQualities.includes(value)) ?? null
          const packet = { url, requestedQuality: requestedQuality || null,
            attemptedQuality: type, resolvedQuality: reported }
          if (ekey) packet.ekey = ekey
          host.finish(id, true, JSON.stringify(packet))
        } else {
          host.finish(id, true, ekey ? JSON.stringify({ url, ekey }) : url)
        }
      } catch (_) { if (!operation.cancelled) host.finish(id, false, '音源解析失败，请核对脚本、音质或网络后重试。') }
      finally { if (resolutions.get(id) === operation) resolutions.delete(id) }
    }
  }
})

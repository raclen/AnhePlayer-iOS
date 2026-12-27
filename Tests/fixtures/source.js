/**
 * @name 协议测试（仅用于测试，不是音乐服务）
 * @version 0.1
 */
lx.on(lx.EVENT_NAMES.request, ({ source, action, info }) => new Promise((resolve, reject) => {
  const song = info.musicInfo
  if (source !== 'wy' || action !== 'musicUrl' || song.musicId !== song.meta.songId || !['128k', '320k'].includes(info.type)) {
    reject(new Error('参数不符合协议')); return
  }
  lx.request('https://fixture.invalid/resolve', { method: 'POST', form: { id: song.musicId, type: info.type } }, (err, resp, body) => {
    if (err || resp.statusCode !== 200) reject(new Error('测试响应无效'))
    else resolve(body.url)
  })
}))
setTimeout(() => lx.send(lx.EVENT_NAMES.inited, { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['320k', '128k'] } } }), 1)

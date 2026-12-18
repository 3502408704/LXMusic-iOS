/**
 * @name 汽水协议测试
 * @version 1.0.0
 */
const { EVENT_NAMES, on, send } = globalThis.lx
send(EVENT_NAMES.inited, { sources: { qs: { type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac'] } } })
on(EVENT_NAMES.request, ({ source, action, info }) => {
  if (source !== 'qs' || action !== 'musicUrl' || typeof info.musicInfo.songmid !== 'string') throw new Error('Invalid qishui request')
  return Promise.resolve('https://media.example/' + info.musicInfo.songmid + '/' + info.type)
})

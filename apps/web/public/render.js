// Same offline Marp bundle as WKWebView. Never run workspace scripts.
importScripts('./engine.js')
onmessage = ({ data: { id, source, themes } }) => {
  try {
    postMessage({ id, ...EdiEngine.render(source, themes), themes: EdiEngine.themes(themes) })
  } catch (error) {
    postMessage({ id, error: String(error) })
  }
}

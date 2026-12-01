// Module resolution hooks for the napi-rs compatibility suite (see
// register.mjs).
const local = {
  ava: './ava.mjs',
  sinon: './sinon.mjs',
  rxjs: './rxjs.mjs',
  'web-streams-polyfill': './web-streams-polyfill.mjs',
}

export async function resolve(specifier, context, nextResolve) {
  if (local[specifier]) return { url: new URL(local[specifier], import.meta.url).href, shortCircuit: true }
  // Polyfills (`core-js/features/promise/with-resolvers.js`): Node.js 22 has them.
  if (specifier.startsWith('core-js/')) return { url: new URL('./empty.mjs', import.meta.url).href, shortCircuit: true }
  try {
    return await nextResolve(specifier, context)
  } catch (error) {
    // TypeScript style `./helpers.js` for `./helpers.ts`.
    if (specifier.startsWith('.') && specifier.endsWith('.js')) {
      return nextResolve(specifier.slice(0, -3) + '.ts', context)
    }
    throw error
  }
}

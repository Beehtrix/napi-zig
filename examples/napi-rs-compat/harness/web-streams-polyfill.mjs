// Stands in for the `web-streams-polyfill` package (a `ReadableStream`
// implementation of its own, handed to `createReadableStreamFromClass`): a
// subclass of the host's, so the addon constructs a class that is not the
// global one.
export class ReadableStream extends globalThis.ReadableStream {}

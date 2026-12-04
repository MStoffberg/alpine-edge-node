// Jest setup file - polyfills for JSDOM
global.TextEncoder = global.TextEncoder || require('util').TextEncoder;
global.TextDecoder = global.TextDecoder || require('util').TextDecoder;
global.ReadableStream = global.ReadableStream || require('stream/web').ReadableStream;
global.WritableStream = global.WritableStream || require('stream/web').WritableStream;
global.TransformStream = global.TransformStream || require('stream/web').TransformStream;
global.MessagePort = global.MessagePort || require('stream/web').MessagePort;
global.MessageChannel = global.MessageChannel || require('stream/web').MessageChannel;
global.Response = global.Response || require('undici').Response;
global.Request = global.Request || require('undici').Request;
global.Headers = global.Headers || require('undici').Headers;
global.fetch = global.fetch || require('undici').fetch;

if (typeof window !== 'undefined' && typeof window.matchMedia !== 'function') {
  Object.defineProperty(window, 'matchMedia', {
    writable: true,
    value: jest.fn().mockImplementation((query) => ({
      matches: false,
      media: query,
      onchange: null,
      addListener: jest.fn(),
      removeListener: jest.fn(),
      addEventListener: jest.fn(),
      removeEventListener: jest.fn(),
      dispatchEvent: jest.fn(),
    })),
  });
}

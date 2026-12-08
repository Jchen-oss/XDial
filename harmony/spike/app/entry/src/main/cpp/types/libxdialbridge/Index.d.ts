/** Runs one core operation on a worker thread; resolves the JSON result. */
export const call: (op: string, a?: string, b?: string, c?: string, n?: number) => Promise<string>;

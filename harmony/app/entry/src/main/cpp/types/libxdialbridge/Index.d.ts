export const create: () => number;
export const release: (handle: number) => void;
export const network: (handle: number, snapshot: string) => number;
export const prepare: (handle: number, request: string) => void;
export const start: (handle: number, fd: number) => void;
export const traffic: (handle: number) => string;
export const recover: (handle: number) => string;
export const validateProfile: (profile: string) => void;

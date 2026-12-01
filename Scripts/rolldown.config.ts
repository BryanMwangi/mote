import { readdirSync } from 'node:fs';
import { defineConfig, type RolldownOptions } from 'rolldown';

/**
 * Every `src/*.ts` file is a script, bundled as a self-contained IIFE into the
 * app's resources. A script that exports `run()` is exposed as `mote<Name>`
 * (reader → moteReader) for Swift to call through `callAsyncJavaScript`, which
 * keeps the name local to the call; a script without exports defines no names.
 */
const entries = readdirSync('src').filter((file) => file.endsWith('.ts') && !file.endsWith('.d.ts'));

export function globalName(entry: string): string {
  return (
    'mote' +
    entry
      .split('-')
      .map((part) => part[0]?.toUpperCase() + part.slice(1))
      .join('')
  );
}

/** Licence notices for code a script bundles from others, kept at the top of its file. */
const notices: Record<string, string> = {
  reader: `
/*
 * Includes Readability (https://github.com/mozilla/readability), version 0.6.0.
 * Copyright (c) 2010 Arc90 Inc
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy
 * of the License at http://www.apache.org/licenses/LICENSE-2.0
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations
 * under the License.
 */`,
};

export default defineConfig(
  entries.map((file): RolldownOptions => {
    const entry = file.replace(/\.ts$/, '');
    return {
      input: `src/${file}`,
      output: {
        file: `../Mote/Resources/Scripts/${entry}.js`,
        format: 'iife',
        name: globalName(entry),
        banner: `// Generated from Scripts/src/${file} by \`pnpm build\`. Do not edit.${notices[entry] ?? ''}`,
        minify: false,
      },
    };
  }),
);

# Epsilon Chess TypeScript SDK

Typed client for the [Epsilon Chess REST API v1](https://github.com/epsilon-records/epsilon-chess/blob/main/docs/api.md).
It has no runtime dependencies and uses the platform's `fetch`.

```ts
import { EpsilonClient } from "@epsilon-records/chess-sdk";

const client = new EpsilonClient(); // http://127.0.0.1:8787
const { decision } = await client.analyze({ moves: ["e4", "e5"], depth: 4 });
console.log(decision?.san, decision?.summary);
```

See the [full guide](https://github.com/epsilon-records/epsilon-chess/blob/main/docs/sdk-typescript.md)
for every method, configuration, errors and development.

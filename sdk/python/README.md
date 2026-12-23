# Epsilon Chess Python SDK

Typed, dependency-free Python client (3.10+) for the
[Epsilon Chess REST API v1](https://github.com/epsilon-records/epsilon-chess/blob/main/docs/api.md).
It is not published to PyPI; install it from a checkout of the repository:

```sh
python -m pip install ./sdk/python
```

Start a server with `cargo run --locked --release --manifest-path api/Cargo.toml`, then:

```python
from epsilon_chess import Client, IllegalMoveError

with Client() as client:  # http://127.0.0.1:8787
    state = client.position(moves=["e4", "e5", "Nf3"])
    print(state.side, len(state.legal))

    analysis = client.analyze(moves=["e4", "e5"], movetime_ms=250)
    if analysis.decision:
        print(analysis.decision.san, analysis.decision.summary)

    try:
        client.move("Ke3", moves=["e4", "e5"])
    except IllegalMoveError as error:
        print(error.message)
```

The full guide is
[docs/sdk-python.md](https://github.com/epsilon-records/epsilon-chess/blob/main/docs/sdk-python.md).
License: GPL-3.0-or-later.

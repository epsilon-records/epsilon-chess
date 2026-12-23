from importlib.metadata import PackageNotFoundError, version

try:
    __version__ = version("epsilon-chess")
except PackageNotFoundError:  # Running from a source tree that is not installed.
    __version__ = "0+unknown"

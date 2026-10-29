"""The calls peer."""

import asyncio


async def pace(due):
    """Paces media frames."""
    await asyncio.sleep(due)

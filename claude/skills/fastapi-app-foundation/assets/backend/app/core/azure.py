from functools import lru_cache

from app.config import Settings


def _kwargs(client_id: str | None, env: str) -> dict:
    if client_id:
        return {"managed_identity_client_id": client_id}
    # Off-Azure, skip IMDS: a stray machine identity would otherwise shadow the developer's `az login`.
    return {"exclude_managed_identity_credential": True} if env != "azure" else {}


@lru_cache(maxsize=4)
def _cached_credential(client_id: str | None, env: str):
    from azure.identity.aio import DefaultAzureCredential

    return DefaultAzureCredential(**_kwargs(client_id, env))


def get_credential(settings: Settings):
    """Async Azure credential: user-assigned managed identity in Azure, `az login` locally."""
    return _cached_credential(settings.azure_client_id, settings.env)


@lru_cache(maxsize=4)
def _cached_sync_credential(client_id: str | None, env: str):
    from azure.identity import DefaultAzureCredential

    return DefaultAzureCredential(**_kwargs(client_id, env))


def get_sync_credential(settings: Settings):
    return _cached_sync_credential(settings.azure_client_id, settings.env)

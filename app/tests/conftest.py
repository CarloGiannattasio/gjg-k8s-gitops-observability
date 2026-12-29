import pytest

from sample_app.main import create_app
from tests.service import Service


@pytest.fixture
def service():
    return Service(create_app())

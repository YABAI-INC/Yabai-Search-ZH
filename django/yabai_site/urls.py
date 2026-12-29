"""URL routes: the dictionary pages and API, accounts, and the admin site."""

from django.conf import settings
from django.contrib import admin
from django.urls import include, path

urlpatterns = [
    path(settings.ADMIN_URL_PATH, admin.site.urls),
    # Log in / sign up: Sign in with Google only. The server keeps no user data; word lists and
    # settings live in the browser and the user's Google Drive.
    path("accounts/", include("accounts.urls")),
    path("", include("dictionary.urls")),
]

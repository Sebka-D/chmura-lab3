"""Wersja aplikacji - jedno miejsce dla Lambdy API (apiVersion) i kontenera (version).

Wersja jest częścią KODU, a nie zmienną środowiskową funkcji: pipeline podmienia sam kod
(update-function-code), więc nowa wersja w odpowiedzi dowodzi, że działa nowy kod.
"""
API_VERSION = "1.1"

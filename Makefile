all: build

build:
	@docker build --pull --tag=crispychrispe/bind9-webmin2 .

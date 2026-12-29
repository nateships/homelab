# Login brute-force limits for the two public apps, plus bot fight
# mode where it cannot break anything. The free plan allows one rate
# limiting rule per zone with a fixed 10s period/timeout.
#
# Bot fight mode is zone-wide with no exceptions on the free plan, so
# it stays OFF for the zone that carries the GitHub webhook hosts
# (webhook deliveries are bot traffic and a JS challenge breaks them).
locals {
  # site-specific: public zone names and hostname (docs/SITE.md)
  ratelimits = {
    # The old seerr zone; throttle the seerr auth endpoints.
    "nateflix.media" = {
      description = "throttle seerr login attempts per source IP"
      expression  = "(starts_with(http.request.uri.path, \"/api/v1/auth/\") and http.request.method eq \"POST\")"
    }
    # birdnet and seerr share this zone with the webhook hosts, so scope
    # by host. The two apps share the one rule that the plan allows.
    # birdnet: all POSTs, because the public app is read-only GETs.
    # seerr: only the auth endpoints, because normal use sends POSTs.
    "nate.cx" = {
      description = "throttle birdnet POSTs and seerr logins per source IP"
      expression = join(" or ", [
        "(http.host eq \"birds.nate.cx\" and http.request.method eq \"POST\")",
        "(http.host eq \"nateflix.nate.cx\" and starts_with(http.request.uri.path, \"/api/v1/auth/\") and http.request.method eq \"POST\")",
      ])
    }
  }
}

resource "cloudflare_bot_management" "seerr_zone" {
  zone_id = local.all_zone_ids["nateflix.media"]
  # Fight mode detects bots with an injected JS probe; the API rejects
  # it unless JS detections are enabled in the same call.
  enable_js  = true
  fight_mode = true
}

resource "cloudflare_ruleset" "ratelimit" {
  for_each = local.ratelimits
  zone_id  = local.all_zone_ids[each.key]
  name     = "rate limits"
  kind     = "zone"
  phase    = "http_ratelimit"
  rules = [{
    description = each.value.description
    expression  = each.value.expression
    action      = "block"
    enabled     = true
    ratelimit = {
      characteristics     = ["ip.src", "cf.colo.id"]
      period              = 10
      requests_per_period = 5
      mitigation_timeout  = 10
    }
  }]
}

# The old seerr hostname sends visitors to the new one until its domain
# ends on 2027-03-04. The redirect needs the DNS record of the old
# hostname, so the seerr ingress must keep that host.
resource "cloudflare_ruleset" "seerr_redirect" {
  zone_id = local.all_zone_ids["nateflix.media"]
  name    = "redirects"
  kind    = "zone"
  phase   = "http_request_dynamic_redirect"
  rules = [{
    description = "redirect seerr to its new hostname"
    expression  = "(http.host eq \"nateflix.media\")"
    action      = "redirect"
    enabled     = true
    action_parameters = {
      from_value = {
        # site-specific: public hostname (docs/SITE.md)
        target_url = {
          expression = "concat(\"https://nateflix.nate.cx\", http.request.uri.path)"
        }
        status_code           = 301
        preserve_query_string = true
      }
    }
  }]
}

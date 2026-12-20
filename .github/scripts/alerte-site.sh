#!/usr/bin/env bash
# Alerte du déploiement du site, appelée par le job « alerte » de deploy_site.yaml.
#
# Pourquoi : du 04/12 au 20/12/2026, chaque build a échoué (Hugo 0.171 avait supprimé
# .Site.Data) et personne ne l'a vu. Le seul signal était l'e-mail d'échec de GitHub,
# envoyé au seul compte qui pousse (le token du pipeline), noyé parmi les autres.
#
# Deux issues, une par sujet, jamais en double (repérées par leur label) :
#
#   alerte-deploiement-site   le site n'est plus mis en ligne (build ou déploiement KO).
#                             Ouverte au premier échec, relancée par un commentaire au plus
#                             une fois par jour tant que ça dure, fermée au premier succès.
#
#   alerte-avertissements-build   le build passe mais Hugo ou le thème signalent des
#                             avertissements (WARN). Hugo et Relearn suivent leur dernière
#                             version : une fonction « deprecated » aujourd'hui est supprimée
#                             quelques versions plus tard (.Site.Data : dépréciée en 0.156,
#                             supprimée en 0.171). Cette issue laisse le temps de corriger
#                             AVANT la casse. Mise à jour sans bruit, fermée quand il n'y a
#                             plus d'avertissement.
#
# Entrées (variables d'environnement) :
#   GH_TOKEN, GH_REPO        jeton et dépôt pour la CLI gh
#   BUILD, DEPLOY            résultats des jobs (success, failure, cancelled, skipped)
#   ERREURS_B64, AVERTISSEMENTS_B64   lignes ERROR / WARN du build, en base64
#   VERSIONS                 « Hugo vX, Relearn Y » utilisés par ce build
#   RUN_URL, SHA             lien du run et commit construit
#   ASSIGNES                 logins GitHub à assigner, séparés par des virgules (facultatif,
#                            variable de dépôt ALERTE_ASSIGNES)
#   RELANCE_HEURES           délai minimal entre deux relances (défaut 20)
set -euo pipefail

LABEL_KO="alerte-deploiement-site"
LABEL_WARN="alerte-avertissements-build"
RELANCE_HEURES="${RELANCE_HEURES:-20}"
SITE_URL="https://opt-nc.github.io/odata-avps/"

decode() { [ -n "${1:-}" ] && printf '%s' "$1" | base64 -d || true; }
ERREURS="$(decode "${ERREURS_B64:-}")"
AVERTISSEMENTS="$(decode "${AVERTISSEMENTS_B64:-}")"

# Labels créés ou remis à jour (idempotent).
gh label create "$LABEL_KO" --color B60205 --force \
  --description "Le site ne se déploie plus (ouverte et fermée par la CI)" >/dev/null
gh label create "$LABEL_WARN" --color FBCA04 --force \
  --description "Avertissements Hugo/Relearn à corriger avant qu'ils ne cassent le build" >/dev/null

issue_ouverte() { gh issue list --state open --label "$1" --limit 1 --json number --jq '.[0].number // empty'; }

assignes=()
if [ -n "${ASSIGNES:-}" ]; then assignes=(--assignee "$ASSIGNES"); fi

# shellcheck disable=SC2016  # les backticks sont du Markdown, pas une substitution
bloc_code() { printf '```text\n%s\n```\n' "$1"; }

# ---------------------------------------------------------------- 1. Site en panne
num_ko="$(issue_ouverte "$LABEL_KO")"

if [ "$BUILD" = "failure" ] || [ "$DEPLOY" = "failure" ]; then
  etape="le build Hugo"
  [ "$BUILD" = "failure" ] || etape="le déploiement GitHub Pages"
  detail="Échec sur ${etape} — ${VERSIONS:-versions inconnues} — commit \`${SHA:0:7}\` — [voir le run](${RUN_URL})"

  if [ -z "$num_ko" ]; then
    corps="Le site ${SITE_URL} n'est plus mis à jour : ${etape} échoue. Les nouvelles offres, les archivages et les communiqués DRH ne sont plus publiés tant que ce n'est pas corrigé.

${detail}
"
    if [ -n "$ERREURS" ]; then corps+="
**Erreurs du build**

$(bloc_code "$ERREURS")"; fi
    corps+="
Hugo et le thème Relearn suivent leur dernière version publiée : si l'erreur parle de « deprecated … removed », une mise à jour a supprimé une fonction encore utilisée dans \`layouts/\`.

_Issue ouverte automatiquement par le workflow « Deploy Hugo site to Pages ». Elle sera fermée toute seule au prochain déploiement réussi._"
    gh issue create --title "🚨 Le site ne se déploie plus" --label "$LABEL_KO,incident" \
      "${assignes[@]}" --body "$corps"
  else
    # Relance au plus une fois par période : le pipeline pousse jusqu'à une dizaine de
    # commits par jour, un commentaire par échec noierait l'alerte sous le bruit.
    dernier="$(gh api "repos/$GH_REPO/issues/$num_ko/comments" --paginate \
      --jq '.[] | select(.user.type == "Bot") | .created_at' | tail -n 1)"
    [ -n "$dernier" ] || dernier="$(gh issue view "$num_ko" --json createdAt --jq .createdAt)"
    age_h=$(( ( $(date -u +%s) - $(date -u -d "$dernier" +%s) ) / 3600 ))
    if [ "$age_h" -ge "$RELANCE_HEURES" ]; then
      corps="⏰ Toujours en panne. ${detail}"
      if [ -n "$ERREURS" ]; then corps+="

$(bloc_code "$ERREURS")"; fi
      gh issue comment "$num_ko" --body "$corps"
    else
      echo "Issue #$num_ko déjà relancée il y a ${age_h} h : pas de nouveau commentaire."
    fi
  fi

elif [ "$BUILD" = "success" ] && [ "$DEPLOY" = "success" ] && [ -n "$num_ko" ]; then
  gh issue close "$num_ko" --comment "✅ Site de nouveau en ligne — ${VERSIONS:-} — commit \`${SHA:0:7}\` — [voir le run](${RUN_URL})"
fi

# ---------------------------------------------------------------- 2. Avertissements
# Évalués seulement quand le build est allé au bout ou a échoué (pas s'il a été annulé).
if [ "$BUILD" != "success" ] && [ "$BUILD" != "failure" ]; then exit 0; fi

num_warn="$(issue_ouverte "$LABEL_WARN")"

if [ -n "$AVERTISSEMENTS" ]; then
  nb=$(printf '%s\n' "$AVERTISSEMENTS" | grep -c .)
  corps="Le build signale **${nb} avertissement(s)** (${VERSIONS:-}). Le site se déploie encore, mais une fonction « deprecated » finit par être supprimée par une version suivante de Hugo ou de Relearn, et le build casse alors du jour au lendemain. À corriger tant que c'est un avertissement.

$(bloc_code "$AVERTISSEMENTS")
Dernière constatation : commit \`${SHA:0:7}\` — [voir le run](${RUN_URL})

_Issue tenue à jour automatiquement par le workflow « Deploy Hugo site to Pages », fermée toute seule quand le build ne signale plus rien._"
  if [ -z "$num_warn" ]; then
    gh issue create --title "⚠️ Avertissements du build Hugo à corriger" --label "$LABEL_WARN" \
      "${assignes[@]}" --body "$corps"
  else
    # Mise à jour du corps, sans commentaire : pas de notification à chaque push.
    gh issue edit "$num_warn" --body "$corps" >/dev/null
  fi
elif [ "$BUILD" = "success" ] && [ -n "$num_warn" ]; then
  gh issue close "$num_warn" --comment "✅ Plus aucun avertissement au build — ${VERSIONS:-} — [voir le run](${RUN_URL})"
fi

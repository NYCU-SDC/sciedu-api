import "@typespec/http";
import "@typespec/versioning";

import "./service/problems.tsp";
import "./service/healthz.tsp";
import "./service/questions.tsp";
import "./service/chat.tsp";
import "./service/content.tsp";
import "./service/auth.tsp";
import "./service/users.tsp";
import "./service/courses.tsp";
import "./service/pages.tsp";
import "./service/experiments.tsp";
import "./service/page-visits.tsp";
import "./service/progress.tsp";
import "./service/peer-chat.tsp";
import "./service/materials.tsp";

using Http;
using Versioning;

@service(#{ title: "SciEdu API" })
@server("https://api.dev.sciedu.sdc.nycu.club", "SciEdu server endpoint")
@versioned(Versions)
@route("/api")
namespace SciEdu;

enum Versions {
  v1: "1.0.0",
}

@format("uuid")
scalar uuid extends string;
